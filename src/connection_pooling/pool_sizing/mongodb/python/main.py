"""Dimensionar o pool · MongoDB · Python (MongoClient: maxPoolSize)

Três medições sobre o tamanho do pool (o limite do servidor está em
../01_server_limits.js):
  1. Os padrões reais do driver instalado.
  2. Fila é feature: com o pool saturado, quem chega espera no cliente; com
     waitQueueTimeoutMS finito, a espera longa vira um erro tratável e o
     servidor nunca executa mais operações que o maxPoolSize. No pymongo a
     leitura cuja espera estourou é repetida uma vez (retryReads, ligado por
     padrão), com nova espera: a espera máxima dobra. Por isso a medição
     do limite de 500 ms usa retryReads=False.
  3. Mais conexão não é mais desempenho: a mesma carga com pools de 1 a
     100. O pool grande não atende mais consultas por segundo, só troca a
     espera na fila do pool por espera dentro do banco.

Rodar: tools/run src/connection_pooling/pool_sizing/mongodb/python/main.py
"""

import hashlib
import os
import re
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor

from pymongo import MongoClient, monitoring
from pymongo.errors import PyMongoError

APP = "pool_sizing"
URL = os.environ.get("MONGO_URL", "mongodb://localhost:57017/?directConnection=true")
WORKERS = 100  # requisições simultâneas na carga
ROUNDS = 10  # consultas que cada uma faz


def check(ok: bool, msg: str) -> None:
    if not ok:
        print(f"    ✘ {msg}")
        sys.exit(1)
    print(f"    ✔ {msg}")


class Meter(monitoring.CommandListener, monitoring.ConnectionPoolListener):
    """O driver informa quanto cada operação esperou por uma conexão e quanto o comando levou."""

    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.waited = self.in_database = 0.0  # segundos
        self.commands = self.opened = self.timeouts = 0

    def reset(self) -> None:
        self.waited = self.in_database = 0.0
        self.commands = 0

    def connection_checked_out(self, event: monitoring.ConnectionCheckedOutEvent) -> None:
        with self.lock:
            self.waited += event.duration

    def connection_check_out_failed(self, event: monitoring.ConnectionCheckOutFailedEvent) -> None:
        with self.lock:
            self.timeouts += event.reason == monitoring.ConnectionCheckOutFailedReason.TIMEOUT

    def succeeded(self, event: monitoring.CommandSucceededEvent) -> None:
        with self.lock:
            self.in_database += event.duration_micros / 1e6
            self.commands += 1

    def connection_created(self, event: monitoring.ConnectionCreatedEvent) -> None:
        with self.lock:
            self.opened += 1

    def ignore(self, event: object) -> None:
        pass

    started = failed = ignore
    pool_created = pool_ready = pool_cleared = pool_closed = ignore
    connection_ready = connection_closed = connection_checked_in = connection_check_out_started = ignore


admin = MongoClient(URL)
rows = admin.lab.pool_load
rows.drop()
rows.insert_many([{"_id": i, "payload": hashlib.md5(str(i).encode()).hexdigest()} for i in range(1, 1001)])

print("Dimensionar o pool · MongoDB · Python (MongoClient: maxPoolSize)")

# ---------------------------------------------------------------------------
print("\nPadrões do driver (lidos de MongoClient(url).options.pool_options)")
unused = MongoClient(URL, connect=False)
options = unused.options.pool_options
unused.close()
defaults = {
    "maxPoolSize": options.max_pool_size,
    "minPoolSize": options.min_pool_size,
    "waitQueueTimeoutMS": options.wait_queue_timeout,
    "maxIdleTimeMS": options.max_idle_time_seconds,
    "maxConnecting": options.max_connecting,
}
for name, value in defaults.items():
    print(f"    {name:<21}{value}")
check(
    defaults == {"maxPoolSize": 100, "minPoolSize": 0, "waitQueueTimeoutMS": None, "maxIdleTimeMS": None, "maxConnecting": 2},
    "até 100 conexões, espera sem limite por uma livre (None), conexão ociosa nunca é fechada (None), 2 conexões abrindo por vez",
)

# ---------------------------------------------------------------------------
print("\nFila é feature: 6 requisições de 300 ms num cliente com maxPoolSize 2 e waitQueueTimeoutMS 500")


def burst(client: MongoClient) -> tuple[int, list[str]]:
    """Dispara as 6 requisições e devolve [consultas rodando no servidor a 150 ms, resultado de cada uma]."""

    def request(i: int) -> str:
        try:
            # $where com sleep segura cada consulta por 300 ms no servidor
            client.lab.pool_load.find_one({"_id": i, "$where": "sleep(300) || true"})
            return "atendida"
        except PyMongoError as error:
            return f"{type(error).__name__}: {error}"

    with ThreadPoolExecutor(max_workers=6) as executor:
        requests = [executor.submit(request, i) for i in range(1, 7)]
        time.sleep(0.15)  # no meio da primeira leva
        current = [{"$currentOp": {"allUsers": True}}, {"$match": {"appName": APP, "active": True, "command.find": "pool_load"}}]
        running = len(list(admin.admin.aggregate(current)))
        return running, [future.result() for future in requests]


client = MongoClient(URL, appname=APP, maxPoolSize=2, waitQueueTimeoutMS=500, retryReads=False)
running, outcomes = burst(client)
client.close()
served = outcomes.count("atendida")
refused = [outcome for outcome in outcomes if outcome != "atendida"]
check(running == 2, f"com 6 requisições em andamento, o servidor executa {running} consultas desta aplicação: as outras esperam no cliente")
check(
    served >= 2 and len(refused) >= 2 and served + len(refused) == 6,
    f"{served} atendidas; {len(refused)} desistiram depois de 500 ms na fila, com um erro que a aplicação trata: {refused[0]}",
)

meter = Meter()
client = MongoClient(URL, appname=APP, maxPoolSize=2, waitQueueTimeoutMS=500, event_listeners=[meter])  # retryReads padrão: True
_, outcomes = burst(client)
client.close()
retried = outcomes.count("atendida")
check(
    meter.timeouts >= 2 and meter.timeouts > 6 - retried,  # mais esperas estouradas do que requisições perdidas
    f"com retryReads no padrão, a leitura cuja espera estourou é repetida uma vez, com nova espera de até 500 ms: "
    f"{meter.timeouts} esperas estouraram e {retried} das 6 foram atendidas",
)

# ---------------------------------------------------------------------------
print(f"\nMais conexão não é mais desempenho: {WORKERS} requisições simultâneas, {WORKERS * ROUNDS} consultas por tamanho de pool")
print("    pool   consultas/s   espera média no pool   tempo médio no banco")


def load(client: MongoClient, rounds: int) -> None:
    """Uma rodada da carga: cada requisição conta os documentos com um filtro sem índice (1.000 lidos, só CPU)."""
    rows = client.lab.pool_load
    pattern = re.compile("abc")

    def worker(_: int) -> None:
        for _ in range(rounds):
            rows.count_documents({"payload": pattern})

    with ThreadPoolExecutor(max_workers=WORKERS) as executor:
        list(executor.map(worker, range(WORKERS)))


answered = 0
within_limit = True
for size in (1, 2, 5, 10, 20, 50, 100):
    meter = Meter()
    client = MongoClient(URL, appname=APP, maxPoolSize=size, event_listeners=[meter])
    load(client, 2)  # aquecimento: abre as conexões, fora da medição
    meter.reset()
    start = time.perf_counter()
    load(client, ROUNDS)
    seconds = time.perf_counter() - start
    commands = meter.commands
    answered += commands
    within_limit = within_limit and meter.opened <= size
    print(
        f"    {size:>4}{commands / seconds:>14.0f}"
        f"{f'{meter.waited * 1000 / commands:.1f} ms':>23}{f'{meter.in_database * 1000 / commands:.1f} ms':>22}"
    )
    client.close()
check(answered == 7 * WORKERS * ROUNDS and within_limit, f"as {answered} consultas responderam e nenhum pool passou do seu maxPoolSize")
admin.close()
