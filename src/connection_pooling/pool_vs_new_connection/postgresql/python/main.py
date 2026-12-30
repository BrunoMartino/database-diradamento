"""Pool × conexão nova · PostgreSQL · Python (psycopg.connect × psycopg_pool.ConnectionPool)

Reproduz o experimento do tema: 1.000 consultas triviais abrindo e fechando
uma conexão a cada uma, e as mesmas 1.000 num pool criado uma vez só. O
pg_backend_pid() de cada resposta diz qual processo do servidor atendeu:
conta-se quantas conexões diferentes cada jeito usou. No fim, 50 consultas
simultâneas num pool de 5 mostram o pool como porteiro: as 50 respondem e o
servidor não vê mais que 5 conexões.

O psycopg_pool abre min_size conexões (4, por padrão) já na subida e as
entrega em rodízio: mesmo com uma consulta por vez, mais de uma conexão
trabalha.

Rodar: tools/run src/connection_pooling/pool_vs_new_connection/postgresql/python/main.py
"""

import os
import sys
import time
from concurrent.futures import ThreadPoolExecutor

import psycopg
from psycopg_pool import ConnectionPool

QUERIES = 1000
CONNINFO = (
    f"host={os.environ.get('PG_HOST', 'localhost')} port={os.environ.get('PG_PORT', '55432')} "
    "user=lab password=lab dbname=lab"
)
QUERY = "SELECT name, pg_backend_pid() AS backend FROM pool_employees WHERE id = %s"


def check(ok: bool, msg: str) -> None:
    if not ok:
        print(f"    ✘ {msg}")
        sys.exit(1)
    print(f"    ✔ {msg}")


def row(label: str, mean: str, connections: str) -> None:
    print(f"    {label:<32}{mean:>18}{connections:>22}")


# autocommit: cada consulta é uma ida ao servidor, sem BEGIN e COMMIT em volta.
with psycopg.connect(CONNINFO, autocommit=True) as setup:
    setup.execute("DROP TABLE IF EXISTS pool_employees")
    setup.execute("CREATE TABLE pool_employees (id int PRIMARY KEY, name text NOT NULL)")
    setup.execute("INSERT INTO pool_employees SELECT g, 'employee ' || g FROM generate_series(1, 1000) g")

print("Pool × conexão nova · PostgreSQL · Python (psycopg.connect × psycopg_pool.ConnectionPool)")
print(f"\n{QUERIES} consultas, uma depois da outra")
row("jeito", "média por consulta", "conexões no servidor")

# Jeito antigo: cada consulta paga conexão, autenticação e encerramento.
old_backends: set[int] = set()
start = time.perf_counter()
for i in range(1, QUERIES + 1):
    conn = psycopg.connect(CONNINFO, autocommit=True)
    old_backends.add(conn.execute(QUERY, [i]).fetchone()[1])
    conn.close()
row("abrir e fechar a cada consulta", f"{(time.perf_counter() - start) * 1000 / QUERIES:.2f} ms", str(len(old_backends)))

# Jeito com pool: UM pool, criado na subida da aplicação, nunca por requisição.
pool = ConnectionPool(CONNINFO, max_size=10, kwargs={"autocommit": True}, open=True)
pool.wait()  # espera as min_size conexões iniciais ficarem prontas
pool_backends: set[int] = set()
start = time.perf_counter()
for i in range(1, QUERIES + 1):
    with pool.connection() as conn:  # pega uma conexão livre, executa e devolve
        pool_backends.add(conn.execute(QUERY, [i]).fetchone()[1])
row("pool (max_size 10)", f"{(time.perf_counter() - start) * 1000 / QUERIES:.2f} ms", str(len(pool_backends)))
pool.close()

check(len(old_backends) == QUERIES, f"abrir e fechar: cada consulta foi atendida por uma conexão diferente ({len(old_backends)})")
check(len(pool_backends) <= 10, f"pool: as {QUERIES} consultas reusaram conexões ({len(pool_backends)}, limite 10)")

# O pool como porteiro: mais requisições simultâneas do que conexões. Cada
# requisição é uma thread; as que não acham conexão livre esperam no pool.
print("\n50 consultas simultâneas num pool de 5")
small = ConnectionPool(CONNINFO, max_size=5, kwargs={"autocommit": True}, open=True)


def request(i: int) -> int:
    with small.connection() as conn:
        sql = "SELECT name, pg_backend_pid() AS backend, pg_sleep(0.01) FROM pool_employees WHERE id = %s"
        return conn.execute(sql, [i]).fetchone()[1]


with ThreadPoolExecutor(max_workers=50) as executor:
    answers = list(executor.map(request, range(1, 51)))
small.close()
burst_backends = set(answers)
check(
    len(answers) == 50 and len(burst_backends) <= 5,
    f"as 50 responderam e o servidor atendeu com no máximo 5 conexões ({len(burst_backends)})",
)
