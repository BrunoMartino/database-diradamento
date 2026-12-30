"""Cache distribuído · Python

Três instâncias da aplicação (A, B e C, a que acabou de subir) leem e alteram
preços de produtos. A fonte da verdade é o PostgreSQL. O mesmo roteiro roda
com três caches:

  1. local       um dicionário na memória de cada instância
  2. Redis       um servidor, compartilhado por todas
  3. Memcached   idem

Prova que, com cache local, a instância B continua servindo o preço velho
depois que A o alterou, e que a instância nova começa com miss em tudo; com
o cache distribuído, o que uma popula as outras aproveitam e a invalidação
feita por uma vale para todas. No fim mede o preço disso: a leitura do cache
deixou de ser um acesso à memória do processo e virou uma viagem de rede.

Linhas com "~" trazem números que mudam a cada execução.

Rodar: tools/run src/cached_data/distributed_cache/python/main.py
"""

import os
import statistics
import sys
import time

import psycopg
import redis
from pymemcache.client.base import Client as Memcached

TABLE = "distributed_cache_products"
PREFIX = "distributed_cache:"
TTL = 60  # segundos; toda chave do cache compartilhado expira sozinha
READS = 2000
PROBES = 500

failed = False


def check(ok: bool, message: str) -> None:
    global failed
    failed = failed or not ok
    print(f"    {'✔' if ok else '✘'} {message}")


db = psycopg.connect(
    host=os.environ.get("PG_HOST", "localhost"),
    port=os.environ.get("PG_PORT", "55432"),
    user="lab", password="lab", dbname="lab", autocommit=True,
)


class LocalCache:
    """Vive na memória do processo: cada instância tem o seu."""

    def __init__(self) -> None:
        self.data: dict[str, str] = {}

    def get(self, key: str) -> str | None:
        return self.data.get(key)

    def set(self, key: str, value: str) -> None:
        self.data[key] = value

    def delete(self, key: str) -> None:
        self.data.pop(key, None)


class RedisCache:
    """Cada instância abre a sua conexão, mas o servidor é o mesmo."""

    def __init__(self) -> None:
        self.client = redis.Redis(
            host=os.environ.get("REDIS_HOST", "localhost"),
            port=int(os.environ.get("REDIS_PORT", "56379")),
            decode_responses=True,
        )

    def get(self, key: str) -> str | None:
        return self.client.get(PREFIX + key)  # None no miss

    def set(self, key: str, value: str) -> None:
        self.client.set(PREFIX + key, value, ex=TTL)

    def delete(self, key: str) -> None:
        self.client.delete(PREFIX + key)


class MemcachedCache:
    def __init__(self) -> None:
        # O padrão do pymemcache é não esperar a resposta do servidor em set e delete
        # (noreply). Aqui a instância espera: só assim, quando change_price retorna,
        # a invalidação já vale para as outras.
        self.client = Memcached(
            (os.environ.get("MEMCACHED_HOST", "localhost"), int(os.environ.get("MEMCACHED_PORT", "51211"))),
            default_noreply=False,
        )

    def get(self, key: str) -> str | None:
        value = self.client.get(PREFIX + key)  # bytes, ou None no miss
        return None if value is None else value.decode()

    def set(self, key: str, value: str) -> None:
        self.client.set(PREFIX + key, value, expire=TTL)

    def delete(self, key: str) -> None:
        self.client.delete(PREFIX + key)


class Instance:
    """Uma instância da aplicação: lê pelo cache e, no miss, vai ao banco."""

    def __init__(self, name: str, cache) -> None:
        self.name, self.cache = name, cache
        self.hits = self.misses = 0

    def price(self, product: int) -> int:
        cached = self.cache.get(f"price:{product}")
        if cached is not None:
            self.hits += 1
            return int(cached)
        self.misses += 1  # miss: uma ida ao banco, e o resultado fica guardado
        (price,) = db.execute(f"SELECT price_cents FROM {TABLE} WHERE id = %s", (product,)).fetchone()
        self.cache.set(f"price:{product}", str(price))
        return price

    def change_price(self, product: int, price: int) -> None:
        db.execute(f"UPDATE {TABLE} SET price_cents = %s WHERE id = %s", (price, product))
        self.cache.delete(f"price:{product}")  # invalida no cache que esta instância enxerga

    def read(self, text: str, products: list[int]) -> list[int]:
        hits, misses = self.hits, self.misses
        prices = [self.price(product) for product in products]
        print(f"   {text} {', '.join(map(str, prices))}  (hits {self.hits - hits}, misses {self.misses - misses})")
        return prices


def scenario(make_cache) -> tuple[list[int], Instance, Instance, Instance]:
    db.execute(f"UPDATE {TABLE} SET price_cents = 10000 WHERE id = 1")
    for product in (1, 2, 3):
        make_cache().delete(f"price:{product}")
    a, b = Instance("A", make_cache()), Instance("B", make_cache())
    a.read("A lê os produtos 1, 2 e 3      →", [1, 2, 3])
    b.read("B lê o produto 1               →", [1])
    a.change_price(1, 12000)
    print("   A muda o preço do produto 1 para 12000: UPDATE no banco e DELETE da chave no cache")
    stale = b.read("B lê o produto 1               →", [1])
    a.read("A lê o produto 1               →", [1])
    c = Instance("C", make_cache())
    c.read("C, recém-iniciada, lê 1, 2 e 3 →", [1, 2, 3])
    total = a.misses + b.misses + c.misses
    print(f"   idas ao banco: A {a.misses}, B {b.misses}, C {c.misses}; {total} no total, para 9 leituras")
    return stale, a, b, c


def stale_reads(a, b) -> int:
    """PROBES vezes: A guarda e apaga uma chave; B, por outra conexão, lê logo em seguida."""
    stale = 0
    for _ in range(PROBES):
        a.set("probe", "old")
        a.delete("probe")
        stale += b.get("probe") is not None
    return stale


def shared(name: str, make_cache) -> None:
    stale, a, b, c = scenario(make_cache)
    probe = stale_reads(a.cache, b.cache)
    print(f"   A guarda e apaga uma chave, B lê em seguida, {PROBES} vezes: B achou a chave apagada {probe} vezes")
    check(stale == [12000] and b.misses == 1, "B leu 12000: a invalidação feita por A valeu para B, que foi ao banco buscar o preço novo")
    check(b.hits == 1 and a.hits == 1, f"o que uma instância popula a outra aproveita: B achou no {name} o que A guardou, e A o que B guardou")
    check(c.hits == 3 and c.misses == 0, "a instância nova já começa com hit: 3 leituras, nenhuma ida ao banco")
    check(a.misses + b.misses + c.misses == 4, "4 idas ao banco, contra 8 com cache local")
    check(probe == 0, "quando o DELETE de uma instância retorna, nenhuma outra lê mais o valor apagado")


def per_read_us(read) -> float:
    """Mediana de 3 rodadas de READS chamadas de read(), em microssegundos por leitura."""
    rounds = []
    for _ in range(3):
        started = time.perf_counter()
        for _ in range(READS):
            read()
        rounds.append((time.perf_counter() - started) / READS * 1e6)
    return statistics.median(rounds)


def main() -> None:
    db.execute(f"DROP TABLE IF EXISTS {TABLE}")
    db.execute(f"CREATE TABLE {TABLE} (id int PRIMARY KEY, name text NOT NULL, price_cents int NOT NULL)")
    db.execute(f"INSERT INTO {TABLE} VALUES (1, 'keyboard', 10000), (2, 'mouse', 5000), (3, 'monitor', 80000)")
    try:
        print("Cache distribuído: local em cada instância ou compartilhado pela rede\n")

        print("1. Cache local: cada instância com o seu, na memória do processo")
        stale, a, b, c = scenario(LocalCache)
        check(stale == [10000] and b.hits == 1, "B serviu 10000 com o banco já em 12000: a invalidação de A não chegou ao cache de B")
        check(c.misses == 3, "a instância nova começou fria: 3 leituras, 3 misses")
        check(a.misses + b.misses + c.misses == 8, "8 idas ao banco: cada instância paga o próprio miss para o mesmo dado")

        print("\n2. Cache distribuído no Redis: uma cópia, vista por todas as instâncias")
        shared("Redis", RedisCache)

        print("\n3. Cache distribuído no Memcached")
        shared("Memcached", MemcachedCache)

        print(f"\n4. O custo: ler do cache virou uma viagem de rede ({READS} leituras da mesma chave, mediana de 3 rodadas)")
        caches = LocalCache(), RedisCache(), MemcachedCache()
        for cache in caches:
            cache.set("price:1", "12000")
        local, in_redis, in_memcached = (per_read_us(lambda cache=cache: cache.get("price:1")) for cache in caches)
        in_db = per_read_us(lambda: db.execute(f"SELECT price_cents FROM {TABLE} WHERE id = %s", (1,)).fetchone())
        print(f"   ~ por leitura: local {local:.3f} µs, Redis {in_redis:.1f} µs, Memcached {in_memcached:.1f} µs")
        print(f"   ~ em relação ao local: Redis {in_redis / local:.0f}x, Memcached {in_memcached / local:.0f}x")
        print(f"   ~ a mesma leitura direto no PostgreSQL, por chave primária: {in_db:.1f} µs, {in_db / in_redis:.1f}x o Redis")
        check(in_redis > local and in_memcached > local, "a leitura remota custa mais que a leitura na memória do processo")
    finally:
        for cache in (RedisCache(), MemcachedCache()):
            for product in (1, 2, 3):
                cache.delete(f"price:{product}")
        db.execute(f"DROP TABLE IF EXISTS {TABLE}")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
