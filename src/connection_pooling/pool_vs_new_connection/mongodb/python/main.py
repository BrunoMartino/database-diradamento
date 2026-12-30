"""Pool × conexão nova · MongoDB · Python (um MongoClient por consulta × um MongoClient)

No MongoDB o pool é o próprio MongoClient. O "jeito antigo" é criar um
cliente a cada requisição. Reproduz o experimento do tema: 1.000 consultas
triviais criando e fechando um cliente a cada uma, e as mesmas 1.000 num
cliente criado uma vez só. Cada comando informa o número da conexão do
servidor que o atendeu (server_connection_id, o connectionId que o servidor
devolve no hello): conta-se quantas conexões diferentes cada jeito usou. No
fim, 50 consultas simultâneas num cliente com maxPoolSize 5.

Rodar: tools/run src/connection_pooling/pool_vs_new_connection/mongodb/python/main.py
"""

import os
import sys
import time
from concurrent.futures import ThreadPoolExecutor

from pymongo import MongoClient, monitoring

QUERIES = 1000
URL = os.environ.get("MONGO_URL", "mongodb://localhost:57017/?directConnection=true")


def check(ok: bool, msg: str) -> None:
    if not ok:
        print(f"    ✘ {msg}")
        sys.exit(1)
    print(f"    ✔ {msg}")


def row(label: str, mean: str, connections: str) -> None:
    print(f"    {label:<32}{mean:>18}{connections:>22}")


class Connections(monitoring.CommandListener):
    """Anota em `seen` a conexão do servidor que atendeu cada find."""

    def __init__(self) -> None:
        self.seen: set[int] = set()

    def started(self, event: monitoring.CommandStartedEvent) -> None:
        if event.command_name == "find" and event.server_connection_id is not None:
            self.seen.add(event.server_connection_id)

    def succeeded(self, event: monitoring.CommandSucceededEvent) -> None:
        pass

    def failed(self, event: monitoring.CommandFailedEvent) -> None:
        pass


admin = MongoClient(URL)


def total_created() -> int:
    return admin.admin.command("serverStatus")["connections"]["totalCreated"]


employees = admin.lab.pool_employees
employees.drop()
employees.insert_many([{"_id": i, "name": f"employee {i}"} for i in range(1, 1001)])

print("Pool × conexão nova · MongoDB · Python (um MongoClient por consulta × um MongoClient)")
print(f"\n{QUERIES} consultas, uma depois da outra")
row("jeito", "média por consulta", "conexões no servidor")

# Jeito antigo: um cliente (um pool inteiro, com monitoramento) por consulta.
old_connections = Connections()
created_before = total_created()
start = time.perf_counter()
for i in range(1, QUERIES + 1):
    client = MongoClient(URL, event_listeners=[old_connections])
    client.lab.pool_employees.find_one({"_id": i})
    client.close()
row("um cliente por consulta", f"{(time.perf_counter() - start) * 1000 / QUERIES:.2f} ms", str(len(old_connections.seen)))
created = total_created() - created_before

# Jeito com pool: UM MongoClient, criado na subida da aplicação.
pool_connections = Connections()
client = MongoClient(URL, maxPoolSize=10, event_listeners=[pool_connections])
shared = client.lab.pool_employees
start = time.perf_counter()
for i in range(1, QUERIES + 1):
    shared.find_one({"_id": i})  # pega uma conexão livre, executa e devolve
row("um cliente (maxPoolSize 10)", f"{(time.perf_counter() - start) * 1000 / QUERIES:.2f} ms", str(len(pool_connections.seen)))
client.close()

check(
    len(old_connections.seen) == QUERIES,
    f"um cliente por consulta: cada consulta foi atendida por uma conexão diferente ({len(old_connections.seen)})",
)
check(
    created >= QUERIES,
    f"um cliente por consulta: com as de monitoramento, o servidor aceitou {created} conexões (connections.totalCreated)",
)
check(
    len(pool_connections.seen) <= 10,
    f"um cliente: as {QUERIES} consultas reusaram conexões ({len(pool_connections.seen)}, limite 10)",
)

# O pool como porteiro: mais requisições simultâneas do que conexões. Cada
# requisição é uma thread; as que não acham conexão livre esperam no pool.
print("\n50 consultas simultâneas num cliente com maxPoolSize 5")
burst_connections = Connections()
small = MongoClient(URL, maxPoolSize=5, event_listeners=[burst_connections])


def request(i: int) -> dict | None:
    # $where com sleep segura cada consulta por 10 ms no servidor
    return small.lab.pool_employees.find_one({"_id": i, "$where": "sleep(10) || true"})


with ThreadPoolExecutor(max_workers=50) as executor:
    answers = list(executor.map(request, range(1, 51)))
small.close()
check(
    all(answer is not None for answer in answers) and len(burst_connections.seen) <= 5,
    f"as 50 responderam e o servidor atendeu com no máximo 5 conexões ({len(burst_connections.seen)})",
)
admin.close()
