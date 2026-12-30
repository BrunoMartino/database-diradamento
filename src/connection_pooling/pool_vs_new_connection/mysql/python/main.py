"""Pool × conexão nova · MySQL · Python (pymysql.connect × MiniPool)

Reproduz o experimento do tema: 1.000 consultas triviais abrindo e fechando
uma conexão a cada uma, e as mesmas 1.000 num pool criado uma vez só. O
CONNECTION_ID() de cada resposta diz qual conexão do servidor atendeu:
conta-se quantas conexões diferentes cada jeito usou. No fim, 50 consultas
simultâneas num pool de 5 mostram o pool como porteiro: as 50 respondem e o
servidor não vê mais que 5 conexões.

O PyMySQL não traz pool. O MiniPool abaixo é o mínimo que um pool faz, para
o exemplo rodar só com o que está instalado; em produção usa-se o pool de
uma biblioteca (o do SQLAlchemy, o PooledDB do DBUtils), que não estão
instaladas aqui e por isso não foram verificadas.

Rodar: tools/run src/connection_pooling/pool_vs_new_connection/mysql/python/main.py
"""

import os
import sys
import threading
import time
from collections.abc import Iterator
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager

import pymysql
from pymysql.constants import SERVER_STATUS

QUERIES = 1000
CONFIG = {
    "host": os.environ.get("MYSQL_HOST", "127.0.0.1"),
    "port": int(os.environ.get("MYSQL_PORT", "53306")),
    "user": "root",
    "password": "lab",
    "database": "lab",
}
QUERY = "SELECT name, CONNECTION_ID() AS backend FROM pool_employees WHERE id = %s"


class PoolTimeout(Exception):
    """Nenhuma conexão ficou livre dentro do tempo de espera."""


class MiniPool:
    """Pool mínimo para o PyMySQL, que não traz um.

    Abre conexões sob demanda até max_size, guarda as ociosas numa pilha e
    enfileira quem chega depois. timeout é o tempo máximo de espera por uma
    conexão livre, em segundos; None espera para sempre.
    """

    def __init__(self, max_size: int, timeout: float | None = None, **connect_args) -> None:
        self.max_size, self.timeout, self.connect_args = max_size, timeout, connect_args
        self.idle: list[pymysql.Connection] = []  # pilha: a última devolvida sai primeiro
        self._slots = threading.Semaphore(max_size)  # uma vaga por conexão em uso
        self._lock = threading.Lock()
        self.opened = 0  # conexões que o pool já abriu
        self.waiting = 0  # pedidos na fila

    def getconn(self) -> pymysql.Connection:
        with self._lock:
            self.waiting += 1
        got = self._slots.acquire(timeout=self.timeout)  # a fila: espera uma vaga
        with self._lock:
            self.waiting -= 1
            if not got:
                raise PoolTimeout(f"nenhuma conexão livre depois de {self.timeout} s")
            if self.idle:
                return self.idle.pop()
        try:
            conn = pymysql.connect(autocommit=True, **self.connect_args)
        except BaseException:
            self._slots.release()  # não abriu: a vaga volta para a fila
            raise
        with self._lock:
            self.opened += 1
        return conn

    def putconn(self, conn: pymysql.Connection) -> None:
        try:
            if conn.server_status & SERVER_STATUS.SERVER_STATUS_IN_TRANS:
                conn.rollback()  # devolve limpa: desfaz a transação que ficou aberta
            with self._lock:
                self.idle.append(conn)
        except pymysql.Error:
            conn.close()  # conexão quebrada não volta para a pilha
        finally:
            self._slots.release()

    @contextmanager
    def connection(self) -> Iterator[pymysql.Connection]:
        conn = self.getconn()
        try:
            yield conn
        finally:
            self.putconn(conn)

    def close(self) -> None:
        with self._lock:
            while self.idle:
                self.idle.pop().close()


def check(ok: bool, msg: str) -> None:
    if not ok:
        print(f"    ✘ {msg}")
        sys.exit(1)
    print(f"    ✔ {msg}")


def row(label: str, mean: str, connections: str) -> None:
    print(f"    {label:<32}{mean:>18}{connections:>22}")


def backend_of(conn: pymysql.Connection, sql: str, employee: int) -> int:
    with conn.cursor() as cursor:
        cursor.execute(sql, [employee])
        return cursor.fetchone()[1]


setup = pymysql.connect(autocommit=True, **CONFIG)
with setup.cursor() as cursor:
    cursor.execute("DROP TABLE IF EXISTS pool_employees")
    cursor.execute("CREATE TABLE pool_employees (id int PRIMARY KEY, name varchar(40) NOT NULL)")
    cursor.executemany("INSERT INTO pool_employees VALUES (%s, %s)", [(i, f"employee {i}") for i in range(1, 1001)])
setup.close()

print("Pool × conexão nova · MySQL · Python (pymysql.connect × MiniPool)")
print(f"\n{QUERIES} consultas, uma depois da outra")
row("jeito", "média por consulta", "conexões no servidor")

# Jeito antigo: cada consulta paga conexão, autenticação e encerramento.
old_backends: set[int] = set()
start = time.perf_counter()
for i in range(1, QUERIES + 1):
    conn = pymysql.connect(autocommit=True, **CONFIG)
    old_backends.add(backend_of(conn, QUERY, i))
    conn.close()
row("abrir e fechar a cada consulta", f"{(time.perf_counter() - start) * 1000 / QUERIES:.2f} ms", str(len(old_backends)))

# Jeito com pool: UM pool, criado na subida da aplicação, nunca por requisição.
pool = MiniPool(max_size=10, **CONFIG)
pool_backends: set[int] = set()
start = time.perf_counter()
for i in range(1, QUERIES + 1):
    with pool.connection() as conn:  # pega uma conexão livre, executa e devolve
        pool_backends.add(backend_of(conn, QUERY, i))
row("pool (max_size 10)", f"{(time.perf_counter() - start) * 1000 / QUERIES:.2f} ms", str(len(pool_backends)))
pool.close()

check(len(old_backends) == QUERIES, f"abrir e fechar: cada consulta foi atendida por uma conexão diferente ({len(old_backends)})")
check(len(pool_backends) <= 10, f"pool: as {QUERIES} consultas reusaram conexões ({len(pool_backends)}, limite 10)")

# O pool como porteiro: mais requisições simultâneas do que conexões. Cada
# requisição é uma thread; as que não acham conexão livre esperam no pool.
print("\n50 consultas simultâneas num pool de 5")
small = MiniPool(max_size=5, **CONFIG)


def request(i: int) -> int:
    with small.connection() as conn:
        return backend_of(conn, "SELECT name, CONNECTION_ID() AS backend, SLEEP(0.01) FROM pool_employees WHERE id = %s", i)


with ThreadPoolExecutor(max_workers=50) as executor:
    answers = list(executor.map(request, range(1, 51)))
small.close()
burst_backends = set(answers)
check(
    len(answers) == 50 and len(burst_backends) <= 5,
    f"as 50 responderam e o servidor atendeu com no máximo 5 conexões ({len(burst_backends)})",
)
