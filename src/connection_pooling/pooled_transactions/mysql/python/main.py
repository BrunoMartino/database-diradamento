"""Transação no pool · MySQL · Python (pymysql + MiniPool)

Consulta avulsa roda em qualquer conexão do pool. Transação precisa da mesma
conexão do início ao fim. Com um pool de bloco `with pool.connection()`, o
erro equivalente ao das consultas avulsas é espalhar a transação por vários
blocos. Prova três coisas:
  1. BEGIN, UPDATE e ROLLBACK, um em cada bloco, caem em conexões
     diferentes: o UPDATE fica fora da transação e o ROLLBACK não o desfaz.
     O MiniPool só não deixa transação pendurada, porque faz rollback do que
     estiver aberto ao receber a conexão de volta.
  2. A forma certa: a transação inteira num bloco só. O with devolve a
     conexão com ou sem erro: é o finally do Python.
  3. O vazamento: conexão pega com getconn() e nunca devolvida seca o pool.
     Com timeout o próximo pedido falha; sem ele, fica na fila.

O PyMySQL não traz pool. O MiniPool abaixo é o mínimo que um pool faz, para
o exemplo rodar só com o que está instalado; em produção usa-se o pool de
uma biblioteca (o do SQLAlchemy, o PooledDB do DBUtils), que não estão
instaladas aqui e por isso não foram verificadas.

Rodar: tools/run src/connection_pooling/pooled_transactions/mysql/python/main.py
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

CONFIG = {
    "host": os.environ.get("MYSQL_HOST", "127.0.0.1"),
    "port": int(os.environ.get("MYSQL_PORT", "53306")),
    "user": "root",
    "password": "lab",
    "database": "lab",
}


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


# Conexão de conferência, fora do pool: enxerga só o que foi confirmado.
admin = pymysql.connect(autocommit=True, **CONFIG)


def ask_admin(sql: str, args: list | None = None) -> tuple:
    with admin.cursor() as cursor:
        cursor.execute(sql, args)
        return cursor.fetchall()


def balances() -> str:
    return ask_admin("SELECT GROUP_CONCAT(balance ORDER BY id SEPARATOR ', ') FROM pool_accounts")[0][0]


def touched_by(account: int) -> int:
    """A conexão que executou a última escrita em cada conta fica gravada na linha."""
    return ask_admin("SELECT touched_by FROM pool_accounts WHERE id = %s", [account])[0][0]


def open_transactions() -> list[int]:
    """Conexões (fora esta) com uma transação aberta, segundo o servidor."""
    sql = """SELECT t.PROCESSLIST_ID FROM performance_schema.events_transactions_current e
               JOIN performance_schema.threads t USING (THREAD_ID)
              WHERE e.STATE = 'ACTIVE' AND t.PROCESSLIST_ID <> CONNECTION_ID()"""
    return [connection for (connection,) in ask_admin(sql)]


def reset() -> None:
    ask_admin("DROP TABLE IF EXISTS pool_accounts")
    ask_admin("CREATE TABLE pool_accounts (id int PRIMARY KEY, balance int NOT NULL, touched_by bigint)")
    ask_admin("INSERT INTO pool_accounts (id, balance) VALUES (1, 100), (2, 100), (3, 100)")


print("Transação no pool · MySQL · Python (pymysql + MiniPool)")
executor = ThreadPoolExecutor(max_workers=4)

# ---------------------------------------------------------------------------
print("\nErrado: BEGIN, UPDATE e ROLLBACK cada um num bloco with pool.connection()")
reset()
pool = MiniPool(max_size=2, **CONFIG)

with pool.connection() as conn:  # a única conexão do pool
    conn.cursor().execute("BEGIN")
    (begin_backend,) = open_transactions()
    print(f"    BEGIN num bloco: o servidor mostra a transação aberta na conexão {begin_backend}")
closed_by_pool = open_transactions() == []  # ao receber a conexão de volta, o MiniPool desfez a transação

# Outra requisição da aplicação chega e ocupa essa conexão por 300 ms.
busy = threading.Event()


def other_request() -> int:
    with pool.connection() as conn, conn.cursor() as cursor:
        busy.set()
        cursor.execute("SELECT CONNECTION_ID(), SLEEP(0.3)")
        return cursor.fetchone()[0]


other = executor.submit(other_request)
busy.wait()
with pool.connection() as conn:
    conn.cursor().execute("UPDATE pool_accounts SET balance = balance - 100, touched_by = CONNECTION_ID() WHERE id = 1")
with pool.connection() as conn:
    conn.cursor().execute("ROLLBACK")  # "desfaz" na conexão que estiver livre: a do UPDATE, que não tem transação
update_backend = touched_by(1)
print(f"    UPDATE em outro bloco: rodou na conexão {update_backend}, porque a {other.result()} estava ocupada com outra requisição")

check(update_backend != begin_backend, f"o UPDATE rodou fora da transação, em outra conexão ({update_backend} ≠ {begin_backend})")
check(
    balances() == "0, 100, 100",
    f"depois do ROLLBACK a conta 1 ficou com saldo 0, não 100: o débito não foi desfeito (saldos: {balances()})",
)
check(
    closed_by_pool and open_transactions() == [],
    f"o MiniPool desfez a transação do BEGIN ao receber a conexão de volta: nenhuma ficou pendurada (transações abertas: {len(open_transactions())})",
)


# Sem transação pendurada no pool, as escritas seguintes não se perdem.
def deposit(account: int) -> None:
    with pool.connection() as conn:
        conn.cursor().execute("UPDATE pool_accounts SET balance = balance + 1 WHERE id = %s AND SLEEP(0.05) = 0", [account])


list(executor.map(deposit, [2, 3]))
pool.close()
check(balances() == "0, 101, 101", f"de duas escritas seguintes, cada uma no seu bloco, nenhuma se perdeu (saldos: {balances()})")

# ---------------------------------------------------------------------------
print("\nCerto: uma conexão dedicada do início ao fim, devolvida pelo with")
reset()
pool = MiniPool(max_size=2, **CONFIG)


def transfer(source: int, target: int, amount: int) -> None:
    with pool.connection() as conn:  # uma conexão só para esta transação; o with a devolve, com ou sem erro
        conn.begin()
        try:
            with conn.cursor() as cursor:
                sql = "UPDATE pool_accounts SET balance = balance + %s, touched_by = CONNECTION_ID() WHERE id = %s"
                cursor.execute(sql, [-amount, source])
                if cursor.execute(sql, [amount, target]) != 1:
                    raise LookupError(f"conta {target} não existe")
            conn.commit()
        except BaseException:
            conn.rollback()
            raise


try:
    transfer(1, 999, 100)
    failure = "não falhou"
except LookupError as error:
    failure = str(error)
check(
    failure == "conta 999 não existe" and balances() == "100, 100, 100",
    f"transferência que falha no meio ({failure}): o ROLLBACK desfez o débito (saldos: {balances()})",
)
transfer(1, 2, 100)
check(
    touched_by(1) == touched_by(2) and balances() == "0, 200, 100",
    f"transferência que dá certo: os dois UPDATE na mesma conexão ({touched_by(1)}) e saldos {balances()}",
)
in_use = pool.opened - len(pool.idle)
check(in_use == 0, f"nos dois casos a conexão voltou ao pool (em uso: {in_use})")
pool.close()

# ---------------------------------------------------------------------------
print("\nVazamento: pool de 2, duas conexões pegas e nunca devolvidas")
pool = MiniPool(max_size=2, timeout=0.3, **CONFIG)
leaked = [pool.getconn(), pool.getconn()]  # faltou o putconn()
try:
    with pool.connection():
        timeout = "respondeu"
except PoolTimeout as error:
    timeout = f"{type(error).__name__}: {error}"
check(timeout != "respondeu", f"com timeout 0.3, o pedido seguinte falha depois de 300 ms: {timeout}")
for conn in leaked:
    pool.putconn(conn)
pool.close()

pool = MiniPool(max_size=2, **CONFIG)  # timeout padrão do MiniPool: None, espera para sempre
leaked = [pool.getconn(), pool.getconn()]


def ask() -> str:
    with pool.connection() as conn, conn.cursor() as cursor:
        cursor.execute("SELECT 'atendido'")
        return cursor.fetchone()[0]


pending = executor.submit(ask)
time.sleep(0.5)
check(
    not pending.done() and pool.waiting == 1,
    f"sem timeout, o pedido seguinte continua na fila depois de 500 ms (na fila: {pool.waiting})",
)
pool.putconn(leaked[0])
check(pending.result() == "atendido", "devolvida uma conexão, o pedido que estava na fila é atendido")
pool.putconn(leaked[1])
pool.close()
executor.shutdown()
admin.close()
