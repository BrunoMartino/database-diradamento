"""Write-through · Python (redis-py + psycopg)

A escrita só é confirmada depois de gravada no PostgreSQL e no Redis, então a
leitura seguinte acha o valor novo no cache sem ir ao banco. O programa mostra
as duas implementações (a aplicação escreve nos dois; uma camada de cache
propaga), mede a latência contra escrever só no banco e contra write-back, e
provoca falha no meio das duas escritas para mostrar que a ordem importa.

Rodar: tools/run src/cached_data/write_through/python/main.py
"""

import os
import statistics
import sys
import time

import psycopg
import redis
from redis.backoff import NoBackoff
from redis.retry import Retry

TTL_MS = 30_000  # mesmo no write-through toda chave nasce com prazo
ROUNDS = 200  # escritas de cada tipo na medição de latência
KEY = "write_through:product:1"
BENCH_KEY = "write_through:product:2"
BENCH_DIRTY = "write_through:dirty"

pg = psycopg.connect(
    host=os.environ.get("PG_HOST", "localhost"),
    port=int(os.environ.get("PG_PORT", "55432")),
    user="lab",
    password="lab",
    dbname="lab",
    autocommit=True,
)
REDIS_HOST = os.environ.get("REDIS_HOST", "localhost")
rd = redis.Redis(host=REDIS_HOST, port=int(os.environ.get("REDIS_PORT", "56379")), decode_responses=True)
# Cache fora do ar: um cliente apontado para uma porta fechada. Todo comando
# falha de verdade, sem derrubar o Redis que os outros exemplos usam. Sem o
# retry zerado, o redis-py insiste 10 vezes antes de devolver o erro.
dead = redis.Redis(host=REDIS_HOST, port=1, socket_connect_timeout=1, retry=Retry(NoBackoff(), 0))

stats = {"hits": 0, "misses": 0, "db_reads": 0, "db_writes": 0, "cache_writes": 0}
checks = 0


def check(ok: bool, msg: str) -> None:
    global checks
    if not ok:
        print(f"    ✘ não confere: {msg}")
        sys.exit(1)
    checks += 1
    print(f"    ✔ {msg}")


def reset_stats() -> None:
    for name in stats:
        stats[name] = 0


# ---- banco e cache ---------------------------------------------------------

def db_read(product_id: int = 1) -> int:
    stats["db_reads"] += 1
    return pg.execute("SELECT price_cents FROM wt_products WHERE id = %s", (product_id,)).fetchone()[0]


def db_write(price: int, product_id: int = 1) -> None:
    stats["db_writes"] += 1
    pg.execute("UPDATE wt_products SET price_cents = %s WHERE id = %s", (price, product_id))


def cache_write(price: int, key: str = KEY, cache: redis.Redis = rd) -> None:
    stats["cache_writes"] += 1
    cache.set(key, price, px=TTL_MS)


def cached() -> int | None:
    """O que está no cache agora, sem contar como leitura da aplicação."""
    raw = rd.get(KEY)
    return None if raw is None else int(raw)


# ---- implementação 1: a aplicação escreve nos dois -------------------------

def write_through(price: int, cache: redis.Redis = rd) -> None:
    """Banco primeiro, cache depois; só retorna com os dois gravados."""
    db_write(price)
    cache_write(price, cache=cache)


def write_cache_first(price: int, cache: redis.Redis = rd) -> None:
    """A ordem invertida, para a seção 4."""
    cache_write(price, cache=cache)
    db_write(price)


def read() -> int:
    raw = rd.get(KEY)
    if raw is not None:
        stats["hits"] += 1
        return int(raw)
    stats["misses"] += 1
    price = db_read()
    cache_write(price)
    return price


# ---- implementação 2: o cache propaga --------------------------------------

class WriteThroughCache:
    """A aplicação só conhece esta camada; quem fala com o banco é ela."""

    def __init__(self, load, save):
        self.load, self.save = load, save

    def put(self, price: int) -> None:
        self.save(price)  # síncrono: não confirma antes de o banco confirmar
        cache_write(price)

    def get(self) -> int:
        raw = rd.get(KEY)
        if raw is not None:
            stats["hits"] += 1
            return int(raw)
        stats["misses"] += 1
        price = self.load()
        cache_write(price)
        return price


# ---- as três escritas da medição -------------------------------------------

def bench_db_only(price: int) -> None:
    db_write(price, 2)


def bench_write_through(price: int) -> None:
    db_write(price, 2)
    cache_write(price, BENCH_KEY)


def bench_write_back(price: int) -> None:
    # Confirma só com o cache: valor e marca de dirty numa viagem (ver ../write_back).
    stats["cache_writes"] += 1
    pipe = rd.pipeline(transaction=True)
    pipe.set(BENCH_KEY, price)
    pipe.sadd(BENCH_DIRTY, 2)
    pipe.execute()


def failed(write, price: int, cache: redis.Redis = rd) -> bool:
    """Roda a escrita e diz se ela falhou para o cliente."""
    try:
        write(price, cache)
        return False
    except (psycopg.Error, redis.RedisError):
        return True


# ---- preparação ------------------------------------------------------------

pg.execute("DROP TABLE IF EXISTS wt_products")
pg.execute(
    "CREATE TABLE wt_products (id int PRIMARY KEY, name text NOT NULL, "
    "price_cents int NOT NULL CHECK (price_cents >= 0))"
)
pg.execute("INSERT INTO wt_products VALUES (1, 'teclado', 10000), (2, 'mouse', 5000)")
rd.delete(KEY, BENCH_KEY, BENCH_DIRTY)

print("Write-through · Redis + PostgreSQL")

print("\n== 1. A aplicação escreve nos dois: só confirma depois do banco e do cache ==")
write_through(11000)
check(db_read() == 11000 and cached() == 11000, "write_through(11000) retornou com o banco e o cache em 11000")
reset_stats()
prices = {read() for _ in range(10)}
check(prices == {11000} and stats["hits"] == 10 and stats["db_reads"] == 0,
      "as 10 leituras seguintes são hit com 11000: 0 consultas ao banco")
has_ttl = 0 < rd.pttl(KEY) <= TTL_MS
rd.delete(KEY)
check(has_ttl and read() == 11000 and stats["db_reads"] == 1 and cached() == 11000,
      "a chave tem TTL; sem ela, a leitura vai ao banco (1 consulta) e repopula o cache")

print("\n== 2. O cache propaga: a aplicação só fala com a camada de cache ==")
cache = WriteThroughCache(load=db_read, save=db_write)
cache.put(12000)
check(db_read() == 12000 and cached() == 12000, "cache.put(12000) retornou com o banco e o cache em 12000")
reset_stats()
check(cache.get() == 12000 and stats["db_reads"] == 0, "cache.get() devolve 12000 sem consulta ao banco")

print("\n== 3. O custo: a escrita espera as duas viagens ==")
writes = {"direto no banco": bench_db_only, "write-through": bench_write_through, "write-back": bench_write_back}
trips = {}
for name, write in writes.items():
    reset_stats()
    write(5000)
    trips[name] = (stats["db_writes"], stats["cache_writes"])
check(trips == {"direto no banco": (1, 0), "write-through": (1, 1), "write-back": (0, 1)},
      "idas por escrita: direto no banco = 1 ao banco; write-through = 1 ao banco + 1 ao cache; write-back = 1 ao cache")
print(f"    {ROUNDS} escritas de cada tipo, intercaladas (mediana por escrita)")
samples = {name: [] for name in writes}
for i in range(ROUNDS):
    for name, write in writes.items():
        started = time.perf_counter()
        write(5000 + i)
        samples[name].append((time.perf_counter() - started) * 1000)
median = {name: statistics.median(values) for name, values in samples.items()}
print(f"    ~ {'direto no banco':<16}{median['direto no banco']:6.2f} ms")
for name in ("write-through", "write-back"):
    ratio = median[name] / median["direto no banco"]
    print(f"    ~ {name:<16}{median[name]:6.2f} ms   {ratio:.1f}x a escrita direto no banco")
check(median["write-back"] < median["direto no banco"] and median["write-back"] < median["write-through"],
      "write-back, que confirma só com o cache, é o mais rápido; write-through paga o banco inteiro")

print("\n== 4. Falha no meio: a ordem das duas escritas importa ==")
print("    ordem cache → banco")
check(failed(write_cache_first, -500) and cached() == -500 and db_read() == 12000,
      "o banco recusa -500 (CHECK): o cliente recebe erro, mas o cache ficou com -500")
check(read() == -500, "os leitores recebem do cache um preço que o banco nunca aceitou")
cache_write(12000)
check(failed(write_cache_first, 12500, dead) and cached() == 12000 and db_read() == 12000,
      "o cache está fora do ar: a escrita para antes do banco e nada muda")
print("    ordem banco → cache")
check(failed(write_through, -500) and cached() == 12000 and db_read() == 12000,
      "o banco recusa -500 (CHECK): a escrita para antes do cache e nada muda")
started = time.perf_counter()
cache_down = failed(write_through, 13000, dead)
down_ms = (time.perf_counter() - started) * 1000
check(cache_down and db_read() == 13000 and cached() == 12000,
      "o cache cai depois do COMMIT: o cliente recebe erro com o banco em 13000 e o cache em 12000")
print(f"    ~ essa escrita levou {down_ms:.0f} ms para falhar")
check(0 < rd.pttl(KEY) <= TTL_MS, "esse 12000 é velho, mas já foi verdade, e tem TTL para sair")

rd.delete(KEY, BENCH_KEY, BENCH_DIRTY)
print(f"\nOK: {checks} conferências")
