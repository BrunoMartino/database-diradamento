"""Transação no pool · PostgreSQL · Python (psycopg_pool.ConnectionPool)

No psycopg_pool não existe consulta avulsa: toda consulta roda dentro de um
bloco `with pool.connection()`, que pega uma conexão e a devolve ao sair. O
erro equivalente ao das consultas avulsas é espalhar a transação por vários
blocos. Prova três coisas:
  1. BEGIN, UPDATE e ROLLBACK, um em cada bloco, caem em conexões
     diferentes: o UPDATE fica fora da transação e o ROLLBACK não o desfaz.
     O psycopg_pool só não deixa transação pendurada: ao sair, o bloco
     fecha o que estiver aberto (COMMIT; ROLLBACK se o bloco lançou).
  2. A forma certa: a transação inteira num bloco só, com conn.transaction().
     O with devolve a conexão com ou sem erro: é o finally do Python.
  3. O vazamento: conexão pega com getconn() e nunca devolvida seca o pool.
     Passado o timeout o próximo pedido falha; até lá, fica na fila. O
     timeout do psycopg_pool é sempre finito (30 s por padrão).

Rodar: tools/run src/connection_pooling/pooled_transactions/postgresql/python/main.py
"""

import os
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor

import psycopg
from psycopg_pool import ConnectionPool, PoolTimeout

APP = "pooled_transactions"
CONNINFO = (
    f"host={os.environ.get('PG_HOST', 'localhost')} port={os.environ.get('PG_PORT', '55432')} "
    "user=lab password=lab dbname=lab"
)


def check(ok: bool, msg: str) -> None:
    if not ok:
        print(f"    ✘ {msg}")
        sys.exit(1)
    print(f"    ✔ {msg}")


# Conexão de conferência, fora do pool: enxerga só o que foi confirmado.
admin = psycopg.connect(CONNINFO, autocommit=True)


def balances() -> str:
    return admin.execute("SELECT string_agg(balance::text, ', ' ORDER BY id) FROM pool_accounts").fetchone()[0]


def open_transactions() -> list[int]:
    """Conexões desta aplicação paradas com uma transação aberta."""
    sql = "SELECT pid FROM pg_stat_activity WHERE application_name = %s AND state = 'idle in transaction'"
    return [pid for (pid,) in admin.execute(sql, [APP]).fetchall()]


def reset() -> None:
    admin.execute("DROP TABLE IF EXISTS pool_accounts")
    admin.execute("CREATE TABLE pool_accounts (id int PRIMARY KEY, balance int NOT NULL)")
    admin.execute("INSERT INTO pool_accounts VALUES (1, 100), (2, 100), (3, 100)")


def new_pool(*, autocommit: bool = False, timeout: float = 30.0) -> ConnectionPool:
    kwargs = {"application_name": APP, "autocommit": autocommit}
    pool = ConnectionPool(CONNINFO, min_size=1, max_size=2, timeout=timeout, kwargs=kwargs, open=True)
    pool.wait()
    return pool


print("Transação no pool · PostgreSQL · Python (psycopg_pool.ConnectionPool)")
executor = ThreadPoolExecutor(max_workers=4)

# ---------------------------------------------------------------------------
print("\nErrado: BEGIN, UPDATE e ROLLBACK cada um num bloco with pool.connection()")
reset()
# autocommit=True: cada comando vai ao servidor como foi escrito, sem o BEGIN
# que o psycopg põe antes do primeiro comando de uma conexão comum.
pool = new_pool(autocommit=True)

with pool.connection() as conn:  # a única conexão do pool
    conn.execute("BEGIN")
    (begin_backend,) = open_transactions()
    print(f"    BEGIN num bloco: o servidor mostra a transação aberta na conexão {begin_backend}")
# Ao sair, o bloco fechou a transação e devolveu a conexão. O servidor guarda o último comando que recebeu nela.
last_command = admin.execute("SELECT query FROM pg_stat_activity WHERE pid = %s", [begin_backend]).fetchone()[0]
closed_by_block = open_transactions() == []

# Outra requisição da aplicação chega e ocupa essa conexão por 300 ms.
busy = threading.Event()


def other_request() -> int:
    with pool.connection() as conn:
        busy.set()
        return conn.execute("SELECT pg_backend_pid(), pg_sleep(0.3)").fetchone()[0]


other = executor.submit(other_request)
busy.wait()
with pool.connection() as conn:
    sql = "UPDATE pool_accounts SET balance = balance - 100 WHERE id = 1 RETURNING pg_backend_pid()"
    update_backend = conn.execute(sql).fetchone()[0]
with pool.connection() as conn:
    conn.execute("ROLLBACK")  # "desfaz" na conexão que estiver livre: a do UPDATE, que não tem transação
print(f"    UPDATE em outro bloco: rodou na conexão {update_backend}, porque a {other.result()} estava ocupada com outra requisição")

check(update_backend != begin_backend, f"o UPDATE rodou fora da transação, em outra conexão ({update_backend} ≠ {begin_backend})")
check(
    balances() == "0, 100, 100",
    f"depois do ROLLBACK a conta 1 ficou com saldo 0, não 100: o débito não foi desfeito (saldos: {balances()})",
)
check(
    closed_by_block and last_command == "COMMIT" and open_transactions() == [],
    f"o bloco with fechou a transação do BEGIN com {last_command} ao devolver a conexão: "
    f"nenhuma ficou pendurada (idle in transaction: {len(open_transactions())})",
)


# Sem transação pendurada no pool, as escritas seguintes não se perdem.
def deposit(account: int) -> None:
    with pool.connection() as conn:
        conn.execute("UPDATE pool_accounts SET balance = balance + 1 WHERE id = %s RETURNING pg_sleep(0.05)", [account])


list(executor.map(deposit, [2, 3]))
pool.close()
check(balances() == "0, 101, 101", f"de duas escritas seguintes, cada uma no seu bloco, nenhuma se perdeu (saldos: {balances()})")

# ---------------------------------------------------------------------------
print("\nCerto: uma conexão dedicada do início ao fim, devolvida pelo with")
reset()
pool = new_pool()


def transfer(source: int, target: int, amount: int) -> list[int]:
    """Transfere e devolve as conexões do servidor que executaram cada comando."""
    with pool.connection() as conn:  # uma conexão só para esta transação; o with a devolve, com ou sem erro
        with conn.transaction():  # BEGIN; COMMIT ao sair, ROLLBACK se o bloco lançar
            sql = "UPDATE pool_accounts SET balance = balance + %s WHERE id = %s RETURNING pg_backend_pid()"
            debit = conn.execute(sql, [-amount, source])
            credit = conn.execute(sql, [amount, target])
            if credit.rowcount != 1:
                raise LookupError(f"conta {target} não existe")
            return [debit.fetchone()[0], credit.fetchone()[0]]


try:
    transfer(1, 999, 100)
    failure = "não falhou"
except LookupError as error:
    failure = str(error)
check(
    failure == "conta 999 não existe" and balances() == "100, 100, 100",
    f"transferência que falha no meio ({failure}): o ROLLBACK desfez o débito (saldos: {balances()})",
)
backends = transfer(1, 2, 100)
check(
    backends[0] == backends[1] and balances() == "0, 200, 100",
    f"transferência que dá certo: os dois UPDATE na mesma conexão ({backends[0]}) e saldos {balances()}",
)
stats = pool.get_stats()
in_use = stats["pool_size"] - stats["pool_available"]
check(in_use == 0, f"nos dois casos a conexão voltou ao pool (em uso: {in_use})")
pool.close()

# ---------------------------------------------------------------------------
print("\nVazamento: pool de 2, duas conexões pegas e nunca devolvidas")
pool = new_pool(timeout=0.3)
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

pool = new_pool()  # timeout padrão: 30 s (o psycopg_pool não tem espera sem limite)
leaked = [pool.getconn(), pool.getconn()]


def ask() -> str:
    with pool.connection() as conn:
        return conn.execute("SELECT 'atendido'").fetchone()[0]


pending = executor.submit(ask)
time.sleep(0.5)
waiting = pool.get_stats()["requests_waiting"]
check(
    not pending.done() and waiting == 1,
    f"com o timeout padrão, de 30 s, o pedido seguinte continua na fila depois de 500 ms (na fila: {waiting})",
)
pool.putconn(leaked[0])
check(pending.result() == "atendido", "devolvida uma conexão, o pedido que estava na fila é atendido")
pool.putconn(leaked[1])
pool.close()
executor.shutdown()
admin.close()
