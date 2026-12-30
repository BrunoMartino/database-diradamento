"""Dimensionar o pool · PostgreSQL · pooler externo: clientes do PgBouncer em modo transaction.

Parte de _pgbouncer_demo.sh, que sobe o PgBouncer e passa a porta dele em
PGBOUNCER_PORT. Abre 200 conexões de cliente no PgBouncer (uma por "instância
da aplicação") e prova, pelo pg_backend_pid() de cada resposta, que o
PostgreSQL atende todas com as 5 conexões de default_pool_size. Depois mede o
que muda para a aplicação no modo transaction: a conexão do servidor só é do
cliente enquanto a transação dura.
"""

import os
import sys
from concurrent.futures import ThreadPoolExecutor

import psycopg

CLIENTS = 200
POOL_SIZE = 5
bouncer = dict(host="127.0.0.1", port=int(os.environ["PGBOUNCER_PORT"]), user="lab", password="lab", autocommit=True)
direct = dict(host=os.environ.get("PG_HOST", "localhost"), port=int(os.environ.get("PG_PORT", "55432")), user="lab", password="lab", dbname="lab", autocommit=True)


def check(ok: bool, msg: str) -> None:
    print(f"    {'✔' if ok else '✘'} {msg}")
    if not ok:
        sys.exit(1)


admin = psycopg.connect(**direct)  # direto no PostgreSQL, sem passar pelo PgBouncer
console = psycopg.connect(dbname="pgbouncer", **bouncer)  # console administrativo do PgBouncer
version = console.execute("SHOW VERSION").fetchone()[0]
print(f"Pooler externo · {version} em modo transaction, default_pool_size = {POOL_SIZE}")

print(f"\n{CLIENTS} conexões de cliente abertas no PgBouncer, 5 consultas em cada uma")
with ThreadPoolExecutor(CLIENTS) as executor:
    clients = list(executor.map(lambda _: psycopg.connect(dbname="lab", **bouncer), range(CLIENTS)))

    def autocommit_queries(conn: psycopg.Connection) -> set[int]:
        return {conn.execute("SELECT pg_backend_pid(), pg_sleep(0.01)").fetchone()[0] for _ in range(5)}

    seen = list(executor.map(autocommit_queries, clients))
    backends = set().union(*seen)
    check(len(backends) <= POOL_SIZE, f"as {CLIENTS * 5} consultas foram atendidas por {len(backends)} conexões do PostgreSQL")

    cursor = console.execute("SHOW POOLS")
    pool = dict(zip([column.name for column in cursor.description], next(row for row in cursor if row[0] == "lab")))
    check(
        pool["cl_active"] + pool["cl_waiting"] == CLIENTS and pool["sv_active"] + pool["sv_idle"] <= POOL_SIZE,
        f"SHOW POOLS no PgBouncer: {pool['cl_active'] + pool['cl_waiting']} clientes conectados, {pool['sv_active'] + pool['sv_idle']} conexões com o servidor",
    )
    from_bouncer = admin.execute("SELECT count(*) FROM pg_stat_activity WHERE pid = ANY(%s)", [list(backends)]).fetchone()[0]
    total = admin.execute("SELECT count(*) FROM pg_stat_activity WHERE backend_type = 'client backend'").fetchone()[0]
    check(from_bouncer <= POOL_SIZE, f"pg_stat_activity no PostgreSQL: {total} conexões ao todo, {from_bouncer} delas do PgBouncer")

    print("\nO que muda para a aplicação no modo transaction")

    def transaction(conn: psycopg.Connection) -> bool:
        with conn.transaction():
            first = conn.execute("SELECT pg_backend_pid(), pg_sleep(0.01)").fetchone()[0]
            return first == conn.execute("SELECT pg_backend_pid()").fetchone()[0]

    same = sum(executor.map(transaction, clients))
    check(same == CLIENTS, f"dentro de uma transação, o cliente fica na mesma conexão do servidor ({same} de {CLIENTS} clientes)")
    hopped = sum(len(pids) > 1 for pids in seen)
    check(hopped > 0, f"fora de transação, comandos seguidos do mesmo cliente caem em conexões diferentes ({hopped} de {CLIENTS} clientes)")

    a, b = clients[0], clients[1]
    a.execute("SET myapp.tenant = 'cliente A'")  # estado de sessão: fica na conexão do servidor, não na do cliente
    leaked = b.execute("SELECT current_setting('myapp.tenant', true)").fetchone()[0]
    check(leaked == "cliente A", f"estado de sessão vaza entre clientes: o cliente B, que não fez SET, leu myapp.tenant = '{leaked}'")

    for conn in clients:
        conn.close()
