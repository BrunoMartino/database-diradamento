"""Transação no pool · MongoDB · Python (MongoClient + ClientSession)

No MongoDB a transação não é amarrada a uma conexão do pool, e sim a uma
sessão: toda operação que faz parte dela precisa receber session=session.
Prova três coisas:
  1. Operação enviada sem a sessão roda fora da transação: o abort não a
     desfaz.
  2. A forma certa: a mesma sessão em todas as operações, encerrada pelo
     with (o finally do Python). As operações de uma transação podem até
     passar por conexões diferentes do pool.
  3. Sessão esquecida com transação aberta não seca o pool, mas deixa a
     transação aberta no servidor, prendendo os documentos que ela tocou.

Rodar: tools/run src/connection_pooling/pooled_transactions/mongodb/python/main.py
"""

import os
import sys
import threading
from concurrent.futures import ThreadPoolExecutor

from pymongo import MongoClient, monitoring
from pymongo.client_session import ClientSession
from pymongo.errors import OperationFailure

URL = os.environ.get("MONGO_URL", "mongodb://localhost:57017/?directConnection=true")


def check(ok: bool, msg: str) -> None:
    if not ok:
        print(f"    ✘ {msg}")
        sys.exit(1)
    print(f"    ✔ {msg}")


# Cliente de conferência, separado do cliente da aplicação.
admin = MongoClient(URL)
committed = admin.lab.pool_accounts


def balances() -> str:
    return ", ".join(str(account["balance"]) for account in committed.find().sort("_id"))


def open_transactions() -> int:
    return admin.admin.command("serverStatus")["transactions"]["currentOpen"]


def reset() -> None:
    committed.drop()
    committed.insert_many([{"_id": account, "balance": 100} for account in (1, 2, 3)])


class Commands(monitoring.CommandListener):
    """Anota a conexão do servidor de cada update e avisa quando um find começa."""

    def __init__(self) -> None:
        self.update_connections: list[int] = []
        self.find_started = threading.Event()

    def started(self, event: monitoring.CommandStartedEvent) -> None:
        if event.command_name == "update" and event.server_connection_id is not None:
            self.update_connections.append(event.server_connection_id)
        if event.command_name == "find":
            self.find_started.set()

    def succeeded(self, event: monitoring.CommandSucceededEvent) -> None:
        pass

    def failed(self, event: monitoring.CommandFailedEvent) -> None:
        pass


# A aplicação: um cliente com pool de 2.
commands = Commands()
client = MongoClient(URL, maxPoolSize=2, event_listeners=[commands])
accounts = client.lab.pool_accounts

print("Transação no pool · MongoDB · Python (MongoClient + ClientSession)")

# ---------------------------------------------------------------------------
print("\nErrado: uma operação sem a sessão no meio da transação")
reset()
with client.start_session() as session:
    session.start_transaction()
    accounts.update_one({"_id": 1}, {"$inc": {"balance": -100}})  # faltou session=session: roda fora da transação
    accounts.update_one({"_id": 2}, {"$inc": {"balance": 100}}, session=session)
    session.abort_transaction()  # a aplicação desiste da transferência
check(
    balances() == "0, 100, 100",
    f"depois do abort a conta 1 ficou com saldo 0, não 100: o débito sem a sessão não foi desfeito (saldos: {balances()})",
)

# ---------------------------------------------------------------------------
print("\nCerto: a mesma sessão em todas as operações, encerrada pelo with")
reset()


def transfer(source: int, target: int, amount: int) -> None:
    def work(session: ClientSession) -> None:
        accounts.update_one({"_id": source}, {"$inc": {"balance": -amount}}, session=session)
        credit = accounts.update_one({"_id": target}, {"$inc": {"balance": amount}}, session=session)
        if credit.matched_count != 1:
            raise LookupError(f"conta {target} não existe")

    # O with encerra a sessão com ou sem erro; sem isso, a sessão e a transação ficam abertas no servidor.
    with client.start_session() as session:
        # with_transaction confirma no fim, aborta se a função lançar e repete em erro transitório
        session.with_transaction(work)


try:
    transfer(1, 999, 100)
    failure = "não falhou"
except LookupError as error:
    failure = str(error)
check(
    failure == "conta 999 não existe" and balances() == "100, 100, 100",
    f"transferência que falha no meio ({failure}): o abort desfez o débito (saldos: {balances()})",
)
transfer(1, 2, 100)
check(balances() == "0, 200, 100", f"transferência que dá certo: saldos {balances()}")

# A transação pertence à sessão, não à conexão: entre os dois updates, outra
# requisição ocupa a conexão que atendeu o primeiro.
reset()
commands.update_connections.clear()
commands.find_started.clear()
with ThreadPoolExecutor(max_workers=1) as executor, client.start_session() as session:
    session.start_transaction()
    accounts.update_one({"_id": 1}, {"$inc": {"balance": -100}}, session=session)
    other = executor.submit(accounts.find_one, {"_id": 3, "$where": "sleep(300) || true"})  # segura a conexão por 300 ms
    commands.find_started.wait()
    accounts.update_one({"_id": 2}, {"$inc": {"balance": 100}}, session=session)
    session.commit_transaction()
    other.result()
first, second = commands.update_connections
check(
    first != second and balances() == "0, 200, 100",
    f"os dois updates da transação passaram por conexões diferentes ({first} e {second}) e ela valeu inteira (saldos: {balances()})",
)

# ---------------------------------------------------------------------------
print("\nSessão esquecida: 3 transações abertas e nunca encerradas, num cliente com maxPoolSize 2")
reset()
open_before = open_transactions()
forgotten: list[ClientSession] = []
for account in (1, 2, 3):
    session = client.start_session()  # faltou o with (ou o end_session())
    session.start_transaction()
    accounts.update_one({"_id": account}, {"$inc": {"balance": -1}}, session=session)
    forgotten.append(session)
check(accounts.find_one({"_id": 1})["balance"] == 100, "o pool não secou: uma consulta nova responde, porque sessão não segura conexão")
opened = open_transactions() - open_before
check(opened == 3, f"o servidor ficou com 3 transações abertas (transactions.currentOpen: +{opened})")


def outcome(write) -> str:
    try:
        write()
        return "gravou"
    except OperationFailure as error:
        return f"{error.details.get('codeName')} ({error.code})"


# update_one do pymongo não aceita maxTimeMS: o limite vai no comando update
update = {"update": "pool_accounts", "updates": [{"q": {"_id": 1}, "u": {"$inc": {"balance": 1}}}], "maxTimeMS": 300}
plain = outcome(lambda: client.lab.command(update))
check(
    plain == "MaxTimeMSExpired (50)",
    f"uma escrita comum num documento preso por elas fica esperando; com maxTimeMS 300 desiste: {plain}",
)

with client.start_session() as session:
    session.start_transaction()
    conflict = outcome(lambda: accounts.update_one({"_id": 1}, {"$inc": {"balance": 1}}, session=session))
check(conflict == "WriteConflict (112)", f"outra transação no mesmo documento falha na hora: {conflict}")

for session in forgotten:
    session.end_session()  # o que o with teria feito: aborta a transação aberta
opened = open_transactions() - open_before
check(
    opened == 0 and balances() == "100, 100, 100",
    f"encerradas as sessões, o servidor volta a 0 transações abertas e nada do que elas fizeram vale (saldos: {balances()})",
)
client.close()
admin.close()
