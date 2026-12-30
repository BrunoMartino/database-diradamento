"""Dimensionar o pool · PostgreSQL · Python (psycopg_pool.ConnectionPool)

Quatro medições sobre o tamanho do pool:
  1. Os padrões reais da biblioteca instalada.
  2. Fila é feature: com o pool saturado, quem chega espera no cliente; com
     tempo de espera finito, a espera longa vira um erro tratável e o
     servidor nunca vê mais conexões que o max_size.
  3. O limite do servidor: a conexão além de max_connections é recusada.
  4. Mais conexão não é mais desempenho: a mesma carga com pools de 1 a
     100. O pool grande não atende mais consultas por segundo, só troca a
     espera na fila do pool por espera dentro do banco.

Rodar: tools/run src/connection_pooling/pool_sizing/postgresql/python/main.py
"""

import inspect
import logging
import os
import sys
import time
from concurrent.futures import ThreadPoolExecutor

import psycopg
from psycopg_pool import ConnectionPool, PoolTimeout

APP = "pool_sizing"
CONNINFO = (
    f"host={os.environ.get('PG_HOST', 'localhost')} port={os.environ.get('PG_PORT', '55432')} "
    "user=lab password=lab dbname=lab"
)
WORKERS = 100  # requisições simultâneas na carga
ROUNDS = 10  # consultas que cada uma faz
WORK = "SELECT count(*) FROM pool_load WHERE payload LIKE '%abc%'"  # varre 5.000 linhas: só CPU
APP_CONNECTIONS = "SELECT count(*) FROM pg_stat_activity WHERE application_name = %s"


def check(ok: bool, msg: str) -> None:
    if not ok:
        print(f"    ✘ {msg}")
        sys.exit(1)
    print(f"    ✔ {msg}")


def new_pool(size: int, timeout: float = 30.0) -> ConnectionPool:
    """Pool de tamanho fixo: abre as `size` conexões na subida e espera ficarem prontas."""
    kwargs = {"application_name": APP, "autocommit": True}  # autocommit: uma ida ao servidor por consulta
    pool = ConnectionPool(CONNINFO, min_size=size, max_size=size, timeout=timeout, kwargs=kwargs, open=True)
    pool.wait()
    return pool


admin = psycopg.connect(CONNINFO, autocommit=True)
admin.execute("DROP TABLE IF EXISTS pool_load")
admin.execute("CREATE TABLE pool_load (id int PRIMARY KEY, payload text NOT NULL)")
admin.execute("INSERT INTO pool_load SELECT g, md5(g::text) FROM generate_series(1, 5000) g")
admin.execute("ANALYZE pool_load")

print("Dimensionar o pool · PostgreSQL · Python (psycopg_pool.ConnectionPool)")

# ---------------------------------------------------------------------------
print("\nPadrões da biblioteca (lidos da assinatura de ConnectionPool.__init__)")
parameters = inspect.signature(ConnectionPool.__init__).parameters
defaults = {name: parameters[name].default for name in ("min_size", "max_size", "timeout", "max_waiting", "max_idle", "max_lifetime")}
for name, value in defaults.items():
    print(f"    {name:<13}{value}")
unopened = ConnectionPool(CONNINFO, open=False)  # sem max_size, o pool não cresce: max_size = min_size
check(
    defaults == {"min_size": 4, "max_size": None, "timeout": 30.0, "max_waiting": 0, "max_idle": 600.0, "max_lifetime": 3600.0}
    and unopened.max_size == 4,
    f"4 conexões abertas na subida e esse é o máximo (max_size None vira {unopened.max_size}), espera de até 30 s por uma livre, "
    "fila sem limite de tamanho (0), conexão ociosa além de min_size fechada depois de 600 s, toda conexão trocada depois de 3600 s",
)

# ---------------------------------------------------------------------------
print("\nFila é feature: 6 requisições de 300 ms num pool de 2, com espera máxima de 500 ms")
pool = new_pool(2, timeout=0.5)


def request(_: int) -> str:
    try:
        with pool.connection() as conn:
            conn.execute("SELECT pg_sleep(0.3)")
        return "atendida"
    except PoolTimeout as error:
        return f"{type(error).__name__}: {error}"


with ThreadPoolExecutor(max_workers=6) as executor:
    requests = [executor.submit(request, i) for i in range(6)]
    time.sleep(0.15)  # no meio da primeira leva
    seen = admin.execute(APP_CONNECTIONS, [APP]).fetchone()[0]
    outcomes = [future.result() for future in requests]
served = outcomes.count("atendida")
refused = [outcome for outcome in outcomes if outcome != "atendida"]
pool.close()
check(seen == 2, f"com 6 requisições em andamento, o servidor vê {seen} conexões desta aplicação: as outras esperam no cliente")
check(
    served >= 2 and len(refused) >= 2 and served + len(refused) == 6,
    f"{served} atendidas; {len(refused)} desistiram depois de 500 ms na fila, com um erro que a aplicação trata: {refused[0]}",
)

# ---------------------------------------------------------------------------
print("\nLimite do servidor: abrir conexões até o banco recusar")
max_connections = int(admin.execute("SHOW max_connections").fetchone()[0])
opened: list[psycopg.Connection] = []
refusal = "nenhuma recusa"
try:
    for _ in range(max_connections + 1):
        opened.append(psycopg.connect(CONNINFO))
except psycopg.OperationalError as error:
    # Nesta falha o psycopg não traz o SQLSTATE (53300): só a mensagem do servidor.
    refusal = f"{type(error).__name__} (sqlstate {error.sqlstate}): {str(error).split('failed: ')[-1].strip()}"
total = admin.execute("SELECT count(*) FROM pg_stat_activity WHERE backend_type = 'client backend'").fetchone()[0]
for conn in opened:
    conn.close()
check(
    "too many clients" in refusal and total == max_connections,
    f"max_connections = {max_connections}: com {total} conexões abertas, a seguinte é recusada com {refusal}",
)

# ---------------------------------------------------------------------------
print(f"\nMais conexão não é mais desempenho: {WORKERS} requisições simultâneas, {WORKERS * ROUNDS} consultas por tamanho de pool")
print("    pool   consultas/s   espera média no pool   tempo médio no banco")


def settle() -> None:
    """Espera o servidor soltar as conexões do pool anterior: o de 100 usa todas as vagas."""
    with psycopg.connect(CONNINFO, autocommit=True) as probe:
        while probe.execute(APP_CONNECTIONS, [APP]).fetchone()[0] > 0:
            time.sleep(0.02)
    time.sleep(0.05)


def load(pool: ConnectionPool, rounds: int) -> tuple[float, float]:
    """Uma rodada da carga: cada requisição (uma thread) pede uma conexão, consulta e devolve."""

    def worker(_: int) -> tuple[float, float]:
        waited = in_database = 0.0
        for _ in range(rounds):
            asked = time.perf_counter()
            with pool.connection() as conn:
                got = time.perf_counter()
                conn.execute(WORK).fetchone()
            waited += got - asked
            in_database += time.perf_counter() - got
        return waited, in_database

    with ThreadPoolExecutor(max_workers=WORKERS) as executor:
        totals = list(executor.map(worker, range(WORKERS)))
    return sum(waited for waited, _ in totals), sum(in_database for _, in_database in totals)


admin.close()  # a conexão de conferência também ocupa vaga no servidor
# O pool de 100 ocupa todas as vagas do servidor. Se uma delas ainda não foi liberada quando ele sobe,
# o psycopg_pool registra um aviso e tenta de novo sozinho: o aviso é esperado e fica fora da saída.
logging.getLogger("psycopg.pool").setLevel(logging.ERROR)
answered = 0
within_limit = True
for size in (1, 2, 5, 10, 20, 50, 100):
    settle()
    pool = new_pool(size)
    load(pool, 2)  # aquecimento, fora da medição
    start = time.perf_counter()
    waited, in_database = load(pool, ROUNDS)
    seconds = time.perf_counter() - start
    queries = WORKERS * ROUNDS
    answered += queries
    within_limit = within_limit and pool.get_stats()["pool_size"] <= size
    print(f"    {size:>4}{queries / seconds:>14.0f}{f'{waited * 1000 / queries:.1f} ms':>23}{f'{in_database * 1000 / queries:.1f} ms':>22}")
    pool.close()
check(answered == 7 * WORKERS * ROUNDS and within_limit, f"as {answered} consultas responderam e nenhum pool passou do seu max_size")
