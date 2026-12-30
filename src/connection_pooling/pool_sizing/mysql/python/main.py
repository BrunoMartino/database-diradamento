"""Dimensionar o pool · MySQL · Python (pymysql + MiniPool)

Quatro medições sobre o tamanho do pool:
  1. Os padrões: o PyMySQL não traz pool, então não há padrão de
     biblioteca para ler; valem os do MiniPool deste exemplo.
  2. Fila é feature: com o pool saturado, quem chega espera no cliente; com
     tempo de espera finito, a espera longa vira um erro tratável e o
     servidor nunca executa mais consultas que o max_size.
  3. O limite do servidor: a conexão além de max_connections é recusada.
  4. Mais conexão não é mais desempenho: a mesma carga com pools de 1 a
     100. O pool grande não atende mais consultas por segundo, só troca a
     espera na fila do pool por espera dentro do banco.

O MiniPool abaixo é o mínimo que um pool faz, para o exemplo rodar só com o
que está instalado; em produção usa-se o pool de uma biblioteca (o do
SQLAlchemy, o PooledDB do DBUtils), que não estão instaladas aqui e por isso
não foram verificadas.

Rodar: tools/run src/connection_pooling/pool_sizing/mysql/python/main.py
"""

import inspect
import os
import pkgutil
import sys
import threading
import time
from collections.abc import Iterator
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager

import pymysql
from pymysql.constants import SERVER_STATUS

CONFIG = {
    "host": os.environ.get("MYSQL_HOST", "127.0.0.1"),
    "port": int(os.environ.get("MYSQL_PORT", "53306")),
    "user": "root",
    "password": "lab",
    "database": "lab",
}
WORKERS = 100  # requisições simultâneas na carga
ROUNDS = 10  # consultas que cada uma faz
WORK = "SELECT COUNT(*) FROM pool_load WHERE payload LIKE '%abc%'"  # varre 5.000 linhas: só CPU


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


admin = pymysql.connect(autocommit=True, **CONFIG)


def ask_admin(sql: str) -> tuple:
    with admin.cursor() as cursor:
        cursor.execute(sql)
        return cursor.fetchall()


def run(conn: pymysql.Connection, sql: str) -> None:
    with conn.cursor() as cursor:
        cursor.execute(sql)
        cursor.fetchall()


ask_admin("DROP TABLE IF EXISTS pool_load")
ask_admin("CREATE TABLE pool_load (id int PRIMARY KEY, payload varchar(32) NOT NULL)")
ask_admin("SET SESSION cte_max_recursion_depth = 5000")
ask_admin(
    "INSERT INTO pool_load (id, payload) WITH RECURSIVE g (n) AS "
    "(SELECT 1 UNION ALL SELECT n + 1 FROM g WHERE n < 5000) SELECT n, MD5(n) FROM g"
)

print("Dimensionar o pool · MySQL · Python (pymysql + MiniPool)")

# ---------------------------------------------------------------------------
print("\nPadrões: o PyMySQL não traz pool (os do MiniPool deste exemplo, lidos da assinatura)")
modules = [module.name for module in pkgutil.walk_packages(pymysql.__path__)]
parameters = inspect.signature(MiniPool.__init__).parameters
required = parameters["max_size"].default is inspect.Parameter.empty
print(f"    max_size  {'obrigatório' if required else parameters['max_size'].default}")
print(f"    timeout   {parameters['timeout'].default}")
check(
    not any("pool" in name for name in modules) and required and parameters["timeout"].default is None,
    f"nenhum dos {len(modules)} módulos do pymysql instalado é um pool; no MiniPool o tamanho é obrigatório "
    "e a espera por uma conexão livre não tem limite (None)",
)

# ---------------------------------------------------------------------------
print("\nFila é feature: 6 requisições de 300 ms num pool de 2, com espera máxima de 500 ms")
pool = MiniPool(max_size=2, timeout=0.5, **CONFIG)


def request(_: int) -> str:
    try:
        with pool.connection() as conn:
            run(conn, "SELECT SLEEP(0.3)")
        return "atendida"
    except PoolTimeout as error:
        return f"{type(error).__name__}: {error}"


with ThreadPoolExecutor(max_workers=6) as executor:
    requests = [executor.submit(request, i) for i in range(6)]
    time.sleep(0.15)  # no meio da primeira leva
    # Conexões que estão executando a consulta de 300 ms, segundo o servidor.
    seen = ask_admin("SELECT COUNT(*) FROM performance_schema.processlist WHERE info LIKE 'SELECT SLEEP(0.3)%'")[0][0]
    outcomes = [future.result() for future in requests]
served = outcomes.count("atendida")
refused = [outcome for outcome in outcomes if outcome != "atendida"]
pool.close()
check(seen == 2, f"com 6 requisições em andamento, o servidor executa {seen} consultas desta aplicação: as outras esperam no cliente")
check(
    served >= 2 and len(refused) >= 2 and served + len(refused) == 6,
    f"{served} atendidas; {len(refused)} desistiram depois de 500 ms na fila, com um erro que a aplicação trata: {refused[0]}",
)

# ---------------------------------------------------------------------------
print("\nLimite do servidor: abrir conexões até o banco recusar")
max_connections = int(ask_admin("SHOW VARIABLES LIKE 'max_connections'")[0][1])
opened: list[pymysql.Connection] = []
refusal = "nenhuma recusa"
try:
    for _ in range(max_connections + 1):
        opened.append(pymysql.connect(**CONFIG))
except pymysql.OperationalError as error:
    code, message = error.args
    refusal = f"{code} {type(error).__name__}: {message}"
total = int(ask_admin("SHOW STATUS LIKE 'Threads_connected'")[0][1])  # contando a conexão de conferência
for conn in opened:
    conn.close()
check(
    refusal.startswith("1040") and total == max_connections + 1,
    f"max_connections = {max_connections}: com {total} conexões abertas (o root tem direito a uma além do limite), "
    f"a seguinte é recusada com {refusal}",
)

# ---------------------------------------------------------------------------
print(f"\nMais conexão não é mais desempenho: {WORKERS} requisições simultâneas, {WORKERS * ROUNDS} consultas por tamanho de pool")
print("    pool   consultas/s   espera média no pool   tempo médio no banco")


def load(pool: MiniPool, rounds: int) -> tuple[float, float]:
    """Uma rodada da carga: cada requisição (uma thread) pede uma conexão, consulta e devolve."""

    def worker(_: int) -> tuple[float, float]:
        waited = in_database = 0.0
        for _ in range(rounds):
            asked = time.perf_counter()
            with pool.connection() as conn:
                got = time.perf_counter()
                run(conn, WORK)
            waited += got - asked
            in_database += time.perf_counter() - got
        return waited, in_database

    with ThreadPoolExecutor(max_workers=WORKERS) as executor:
        totals = list(executor.map(worker, range(WORKERS)))
    return sum(waited for waited, _ in totals), sum(in_database for _, in_database in totals)


answered = 0
within_limit = True
for size in (1, 2, 5, 10, 20, 50, 100):
    # Espera o servidor encerrar as conexões do pool anterior: 50 que ainda
    # fecham mais 100 novas chegariam perto demais de max_connections.
    while int(ask_admin("SHOW STATUS LIKE 'Threads_connected'")[0][1]) > 5:
        time.sleep(0.02)
    pool = MiniPool(max_size=size, **CONFIG)
    load(pool, 2)  # aquecimento: abre as conexões, fora da medição
    start = time.perf_counter()
    waited, in_database = load(pool, ROUNDS)
    seconds = time.perf_counter() - start
    queries = WORKERS * ROUNDS
    answered += queries
    within_limit = within_limit and pool.opened <= size
    print(f"    {size:>4}{queries / seconds:>14.0f}{f'{waited * 1000 / queries:.1f} ms':>23}{f'{in_database * 1000 / queries:.1f} ms':>22}")
    pool.close()
check(answered == 7 * WORKERS * ROUNDS and within_limit, f"as {answered} consultas responderam e nenhum pool passou do seu max_size")
admin.close()
