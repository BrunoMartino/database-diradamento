"""Write-back · Python (redis-py + pymemcache + psycopg)

A escrita é confirmada assim que entra no Redis. A chave fica marcada como
dirty e vai para o PostgreSQL depois, em lote (flush). O programa conta os
UPDATEs que chegam ao banco (100 escritas na mesma chave viram 1), mostra o
que o flush precisa cuidar (escrita no meio do flush, falha do lote) e a
perda: a escrita confirmada some se o cache morrer antes do flush.

A morte do cache é simulada apagando as chaves write_back:*, para não derrubar
o Redis dos outros exemplos. A morte de verdade está em ../_real_crash.sh.

Rodar: tools/run src/cached_data/write_back/python/main.py
"""

import os
import sys
import time

import psycopg
import redis
from pymemcache.client.base import Client as Memcached

TTL_MS = 30_000  # TTL das chaves limpas (cópia do que já está no banco)
DIRTY = "write_back:dirty"  # ids alterados no cache e ainda não gravados no banco
FLUSHING = "write_back:flushing"  # lote que o flush pegou e ainda não confirmou
MC_DIRTY = "write_back_dirty"

pg = psycopg.connect(
    host=os.environ.get("PG_HOST", "localhost"),
    port=int(os.environ.get("PG_PORT", "55432")),
    user="lab",
    password="lab",
    dbname="lab",
    autocommit=True,
)
rd = redis.Redis(
    host=os.environ.get("REDIS_HOST", "localhost"),
    port=int(os.environ.get("REDIS_PORT", "56379")),
    decode_responses=True,
)
mc = Memcached((os.environ.get("MEMCACHED_HOST", "localhost"), int(os.environ.get("MEMCACHED_PORT", "51211"))))

checks = 0


def check(ok: bool, msg: str) -> None:
    global checks
    if not ok:
        print(f"    ✘ não confere: {msg}")
        sys.exit(1)
    checks += 1
    print(f"    ✔ {msg}")


def key(article_id: int) -> str:
    return f"write_back:article:{article_id}"


# ---- banco: views é o dado; updates conta quantos UPDATEs a linha recebeu ----

def db_row(article_id: int) -> tuple[int, int]:
    return pg.execute("SELECT views, updates FROM wb_articles WHERE id = %s", (article_id,)).fetchone()


def db_update(article_id: int, views: int) -> None:
    pg.execute("UPDATE wb_articles SET views = %s, updates = updates + 1 WHERE id = %s", (views, article_id))


# ---- write-back ------------------------------------------------------------

def write(article_id: int, views: int) -> None:
    """Confirma só com o cache: grava o valor (sem TTL) e marca a chave como dirty."""
    pipe = rd.pipeline(transaction=True)
    pipe.set(key(article_id), views)
    pipe.sadd(DIRTY, article_id)
    pipe.execute()


def read(article_id: int) -> int:
    raw = rd.get(key(article_id))
    if raw is not None:
        return int(raw)
    views = db_row(article_id)[0]
    rd.set(key(article_id), views, px=TTL_MS)
    return views


def take_dirty() -> dict[int, int]:
    """Flush, passo 1: troca atômica dirty → flushing e leitura dos valores do lote."""
    pipe = rd.pipeline(transaction=True)
    pipe.sunionstore(FLUSHING, FLUSHING, DIRTY)  # junta o que sobrou de um flush que falhou
    pipe.delete(DIRTY)
    pipe.execute()
    ids = sorted(int(member) for member in rd.smembers(FLUSHING))
    values = rd.mget([key(i) for i in ids]) if ids else []
    return {i: int(value) for i, value in zip(ids, values) if value is not None}


def write_batch(batch: dict[int, int]) -> None:
    """Flush, passo 2: uma transação, um UPDATE por chave dirty."""
    with pg.transaction():
        for article_id, views in batch.items():
            db_update(article_id, views)


# A chave limpa volta a ter TTL, a não ser que tenha sido escrita de novo.
EXPIRE_IF_CLEAN = rd.register_script("""
if redis.call('SISMEMBER', KEYS[2], ARGV[1]) == 0 then
  return redis.call('PEXPIRE', KEYS[1], ARGV[2])
end
return 0
""")


def finish(batch: dict[int, int]) -> None:
    """Flush, passo 3: só depois do COMMIT o lote é esquecido."""
    for article_id in batch:
        EXPIRE_IF_CLEAN(keys=[key(article_id), DIRTY], args=[article_id, TTL_MS])
    rd.delete(FLUSHING)


def flush() -> int:
    batch = take_dirty()
    write_batch(batch)
    finish(batch)
    return len(batch)


def ms_since(started: float) -> float:
    return (time.perf_counter() - started) * 1000


# ---- preparação ------------------------------------------------------------

pg.execute("DROP TABLE IF EXISTS wb_articles")
pg.execute(
    "CREATE TABLE wb_articles (id int PRIMARY KEY, title text NOT NULL, "
    "views int NOT NULL CHECK (views >= 0), updates int NOT NULL DEFAULT 0)"
)
pg.execute("INSERT INTO wb_articles (id, title, views) VALUES "
           "(1, 'caching', 100), (2, 'indexing', 200), (3, 'locking', 300), (4, 'pooling', 0)")
rd.delete(key(1), key(2), key(3), DIRTY, FLUSHING)

print("Write-back · Redis + PostgreSQL")

print("\n== 1. A escrita é confirmada só com o cache ==")
write(1, 101)
check(rd.get(key(1)) == "101" and db_row(1) == (100, 0),
      "write(1, 101) retornou: cache em 101, banco ainda em 100 e nenhum UPDATE")
check(rd.sismember(DIRTY, 1) and rd.pttl(key(1)) == -1,
      "a chave está no conjunto dirty e não tem TTL: é a única cópia do valor novo")
check(read(1) == 101 and db_row(1)[0] == 100, "quem lê pelo cache vê 101; quem consulta o banco vê 100")

print("\n== 2. Flush: as chaves dirty vão para o banco em lote ==")
write(2, 201)
write(3, 301)
check(flush() == 3 and [db_row(i) for i in (1, 2, 3)] == [(101, 1), (201, 1), (301, 1)],
      "o flush gravou as 3 chaves dirty numa transação: 1 UPDATE por linha")
check(rd.scard(DIRTY) == 0 and rd.exists(FLUSHING) == 0 and all(0 < rd.pttl(key(i)) <= TTL_MS for i in (1, 2, 3)),
      "o conjunto dirty esvaziou e as chaves, agora cópias do banco, ganharam TTL")

print("\n== 3. Escritas repetidas na mesma chave viram um UPDATE só ==")
started = time.perf_counter()
for views in range(102, 202):
    write(1, views)
cache_ms = ms_since(started)
started = time.perf_counter()
flushed = flush()
flush_ms = ms_since(started)
check(flushed == 1 and db_row(1) == (201, 2), "write-back: 100 escritas confirmadas, 1 UPDATE no banco (views = 201)")
started = time.perf_counter()
for views in range(1, 101):
    db_update(4, views)
direct_ms = ms_since(started)
check(db_row(4) == (100, 100), "direto no banco: as mesmas 100 escritas são 100 UPDATEs")
print(f"    ~ 100 escritas no cache: {cache_ms:.0f} ms, mais {flush_ms:.0f} ms do flush; direto no banco: {direct_ms:.0f} ms")

print("\n== 4. Escrita que chega no meio do flush ==")
print("    flush ingênuo: lê o conjunto, grava no banco e só então apaga o conjunto")
write(1, 300)
naive = {int(i): int(rd.get(key(int(i)))) for i in rd.smembers(DIRTY)}  # [flush]   SMEMBERS + GET: leu 300
write(1, 301)  # [cliente] nova escrita, confirmada
write_batch(naive)  # [flush]   UPDATE com o 300 que tinha lido
rd.delete(DIRTY)  # [flush]   apaga o conjunto, e a marca do 301 vai junto
check(rd.get(key(1)) == "301" and db_row(1)[0] == 300 and flush() == 0,
      "cache em 301, banco em 300 e nada marcado: o 301 confirmado não chega mais ao banco")
print("    flush com troca atômica: o lote sai do conjunto antes de ser lido")
write(1, 400)
batch = take_dirty()  # [flush]   move dirty → flushing e lê 400
write(1, 401)  # [cliente] nova escrita: entra num conjunto dirty novo
write_batch(batch)  # [flush]   UPDATE com 400
finish(batch)
check(db_row(1)[0] == 400 and rd.sismember(DIRTY, 1) and rd.pttl(key(1)) == -1,
      "banco em 400 e a chave continua dirty, sem TTL, por causa do 401")
check(flush() == 1 and db_row(1)[0] == 401, "o flush seguinte leva o 401 ao banco")

print("\n== 5. Falha de flush: o banco só opina depois da confirmação ==")
write(2, -5)
write(3, 77)
print("    write(2, -5) e write(3, 77) confirmadas; a tabela tem CHECK (views >= 0)")
try:
    flush()
    flush_failed = False
except psycopg.errors.CheckViolation:
    flush_failed = True
check(flush_failed and db_row(2)[0] == 201 and db_row(3)[0] == 301,
      "o flush falha no CHECK e desfaz o lote: nem o 77, que era válido, chegou ao banco")
check(rd.smembers(FLUSHING) == {"2", "3"}, "as duas chaves continuam no lote para a próxima tentativa")
write(2, 5)
check(flush() == 2 and db_row(2)[0] == 5 and db_row(3)[0] == 77,
      "corrigido o valor, o flush seguinte grava as duas")

print("\n== 6. A perda: o cache morre antes do flush ==")
write(1, 500)
check(read(1) == 500 and db_row(1)[0] == 401, "write(1, 500) confirmada: cache em 500, banco em 401")
rd.delete(key(1), key(2), key(3), DIRTY, FLUSHING)
print("    (simulação: as chaves write_back:* foram apagadas, como num Redis que reiniciou vazio)")
check(flush() == 0 and db_row(1)[0] == 401 and read(1) == 401,
      "o flush não tem o que gravar e o banco continua em 401: a escrita confirmada sumiu")
pipe = rd.pipeline(transaction=True)
pipe.set(key(1), 600, px=200)  # o erro: chave dirty com TTL
pipe.sadd(DIRTY, 1)
pipe.execute()
time.sleep(0.3)
check(flush() == 0 and db_row(1)[0] == 401,
      "chave dirty com TTL dá no mesmo: expirou antes do flush e o 600 confirmado sumiu")

print("\n== 7. Memcached: o conjunto dirty não tem onde morar ==")
print("    sem conjunto nem transação, a lista de ids vira uma string montada com append")
mc.set(MC_DIRTY, "")
mc.append(MC_DIRTY, "1,")
mc.append(MC_DIRTY, "2,")
taken = mc.get(MC_DIRTY).decode()  # [flush]   get: leu "1,2,"
mc.append(MC_DIRTY, "3,")  # [cliente] marca a chave 3
mc.delete(MC_DIRTY)  # [flush]   delete: a marca da chave 3 vai junto
check(taken == "1,2," and mc.get(MC_DIRTY) is None,
      'ler e apagar são dois comandos: o flush levou "1,2," e a marca da chave 3 se perdeu')

rd.delete(key(1), key(2), key(3), DIRTY, FLUSHING)
print(f"\nOK: {checks} conferências")
