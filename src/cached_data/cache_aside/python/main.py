"""Cache-aside · Python (redis-py + psycopg)

A aplicação lê do Redis; no miss, lê do PostgreSQL e grava no cache com TTL;
na escrita, grava no banco e apaga a chave. O programa conta hits, misses e
consultas ao banco, reproduz em ordem controlada a janela de inconsistência
(o leitor atrasado grava o valor velho depois da invalidação) e mede o que
cada mitigação muda: TTL curto, valor versionado e double-delete.

Rodar: tools/run src/cached_data/cache_aside/python/main.py
"""

import json
import os
import sys
import time

import psycopg
import redis

TTL_MS = 30_000  # TTL de trabalho: toda chave nasce com prazo
BUG_TTL_MS = 1_000  # TTL da seção 2: quanto dura o dado velho de uma invalidação esquecida
SHORT_TTL_MS = 300  # TTL curto da seção 6
TOMBSTONE_TTL_MS = 1_000  # por quanto tempo a lápide da seção 7 guarda a versão
DELAY_MS = 200  # atraso da segunda remoção do double-delete
KEY = "cache_aside:product:1"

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

stats = {"hits": 0, "misses": 0, "db_reads": 0, "cache_sets": 0}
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


# ---- banco: a fonte da verdade ---------------------------------------------

def db_get() -> dict:
    stats["db_reads"] += 1
    row = pg.execute("SELECT id, name, price_cents, version FROM ca_products WHERE id = 1").fetchone()
    return {"id": row[0], "name": row[1], "price_cents": row[2], "version": row[3]}


def db_update(price: int) -> dict:
    row = pg.execute(
        "UPDATE ca_products SET price_cents = %s, version = version + 1 WHERE id = 1 "
        "RETURNING id, name, price_cents, version",
        (price,),
    ).fetchone()
    return {"id": row[0], "name": row[1], "price_cents": row[2], "version": row[3]}


# ---- cache -----------------------------------------------------------------

def cache_set(product: dict, ttl_ms: int) -> bool:
    stats["cache_sets"] += 1
    rd.set(KEY, json.dumps(product), px=ttl_ms)
    return True


def cache_peek() -> dict | None:
    """O que está no cache agora, sem contar como leitura da aplicação."""
    raw = rd.get(KEY)
    return json.loads(raw) if raw is not None else None


# Só grava se a versão que chega não for menor que a que já está na chave.
# GET, comparação e SET rodam como um comando só dentro do Redis.
SET_IF_NEWER = rd.register_script("""
local current = redis.call('GET', KEYS[1])
if current and cjson.decode(current).version > tonumber(ARGV[1]) then
  return 0
end
redis.call('SET', KEYS[1], ARGV[2], 'PX', ARGV[3])
return 1
""")


def cache_set_versioned(product: dict, ttl_ms: int) -> bool:
    stats["cache_sets"] += 1
    return SET_IF_NEWER(keys=[KEY], args=[product["version"], json.dumps(product), ttl_ms]) == 1


# ---- o padrão --------------------------------------------------------------

def get_product(ttl_ms: int = TTL_MS, populate=cache_set) -> dict:
    """Leitura cache-aside: cache primeiro; no miss, banco e depois cache."""
    raw = rd.get(KEY)
    if raw is not None:
        product = json.loads(raw)
        if not product.get("tombstone"):  # lápide (seção 7) conta como miss
            stats["hits"] += 1
            return product
    stats["misses"] += 1
    product = db_get()
    populate(product, ttl_ms)
    return product


def invalidate(_product: dict) -> None:
    rd.delete(KEY)


def invalidate_with_tombstone(product: dict) -> None:
    tombstone = {"version": product["version"], "tombstone": True}
    SET_IF_NEWER(keys=[KEY], args=[product["version"], json.dumps(tombstone), TOMBSTONE_TTL_MS])


def update_price(price: int) -> dict:
    """Escrita cache-aside: grava no banco e apaga a chave."""
    product = db_update(price)
    invalidate(product)
    return product


def race(new_price: int, ttl_ms: int, invalidate=invalidate, populate=cache_set) -> tuple[dict, bool]:
    """A janela, passo a passo: A lê o valor velho, B grava e invalida, A popula o cache."""
    rd.delete(KEY)
    assert rd.get(KEY) is None  # [leitor A]   GET: miss
    old = db_get()  # [leitor A]   SELECT: valor velho, ainda fora do cache
    invalidate(db_update(new_price))  # [escritor B] UPDATE + invalidação
    stored = populate(old, ttl_ms)  # [leitor A]   grava no cache o que tinha lido
    return old, stored


# ---- preparação ------------------------------------------------------------

pg.execute("DROP TABLE IF EXISTS ca_products")
pg.execute(
    "CREATE TABLE ca_products (id int PRIMARY KEY, name text NOT NULL, "
    "price_cents int NOT NULL, version int NOT NULL DEFAULT 1)"
)
pg.execute("INSERT INTO ca_products (id, name, price_cents) VALUES (1, 'teclado', 10000)")
rd.delete(KEY)

print("Cache-aside · Redis + PostgreSQL")

print("\n== 1. Leitura: miss na primeira vez, hit nas seguintes ==")
first = get_product()
print(f"    leitura 1: miss, foi ao banco e gravou no cache (preço {first['price_cents']})")
for _ in range(9):
    get_product()
print("    leituras 2 a 10: vieram do cache")
check(stats == {"hits": 9, "misses": 1, "db_reads": 1, "cache_sets": 1},
      "10 leituras = 1 miss, 9 hits e 1 consulta ao banco")

print("\n== 2. TTL: toda chave nasce com prazo ==")
check(0 < rd.pttl(KEY) <= TTL_MS, f"a chave tem TTL: PTTL entre 1 e {TTL_MS} ms")
rd.delete(KEY)
get_product(BUG_TTL_MS)
db_update(12000)
print(f"    chave regravada com TTL de {BUG_TTL_MS} ms; outro sistema muda o preço no banco e não invalida")
check(get_product(BUG_TTL_MS)["price_cents"] == 10000, "o cache serve 10000 com o banco em 12000")
time.sleep((BUG_TTL_MS + 100) / 1000)
check(get_product(BUG_TTL_MS)["price_cents"] == 12000,
      f"passado o TTL a leitura dá miss e traz 12000: o dado velho durou no máximo {BUG_TTL_MS} ms")
rd.set(KEY, json.dumps(db_get()))  # o erro: SET sem expiração
db_update(12500)
time.sleep((BUG_TTL_MS + 100) / 1000)
check(rd.pttl(KEY) == -1 and get_product()["price_cents"] == 12000,
      "a mesma chave sem TTL (PTTL = -1) continua servindo 12000 com o banco em 12500")

print("\n== 3. Escrita: grava no banco e apaga a chave ==")
update_price(13000)
check(rd.exists(KEY) == 0, "depois de update_price(13000) a chave não existe no cache")
reset_stats()
check(get_product()["price_cents"] == 13000 and stats["misses"] == 1,
      "a leitura seguinte dá miss, lê 13000 do banco e repopula")
check(get_product()["price_cents"] == 13000 and stats["hits"] == 1, "a leitura depois dela é hit com 13000")

print("\n== 4. Por que apagar a chave em vez de atualizar o valor ==")
print("    atualizando o cache na escrita, com dois escritores em ordem trocada:")
print("    [A] UPDATE 14000   [B] UPDATE 15000   [B] SET 15000   [A] SET 14000")
from_a = db_update(14000)
from_b = db_update(15000)
cache_set(from_b, TTL_MS)
cache_set(from_a, TTL_MS)
check(db_get()["price_cents"] == 15000 and cache_peek()["price_cents"] == 14000,
      "banco em 15000, cache em 14000: ficou no cache a escrita mais antiga")
print("    apagando a chave, na mesma ordem:")
print("    [A] UPDATE 14000   [B] UPDATE 15000   [B] DEL   [A] DEL")
db_update(14000)
db_update(15000)
rd.delete(KEY)
rd.delete(KEY)
check(rd.exists(KEY) == 0 and get_product()["price_cents"] == 15000,
      "a chave não existe; o próximo leitor lê 15000 do banco")
reset_stats()
for price in (15100, 15200, 15300, 15400, 15500):
    cache_set(db_update(price), TTL_MS)
sets_updating = stats["cache_sets"]
reset_stats()
for price in (15600, 15700, 15800, 15900, 16000):
    update_price(price)
check(sets_updating == 5 and stats["cache_sets"] == 0,
      "5 escritas sem leitura entre elas: atualizando, 5 valores gravados no cache e nunca lidos; apagando, 0")

print("\n== 5. A janela de inconsistência, em ordem controlada ==")
print("    [leitor A]   GET: miss")
print("    [leitor A]   SELECT: preço 16000 (ainda não gravou no cache)")
print("    [escritor B] UPDATE preço = 17000 e DEL da chave")
print("    [leitor A]   SET com o 16000 que tinha lido")
race(17000, TTL_MS)
check(db_get()["price_cents"] == 17000 and cache_peek()["price_cents"] == 16000,
      "banco em 17000, cache em 16000: a invalidação de B já passou")
reset_stats()
prices = {get_product()["price_cents"] for _ in range(5)}
check(prices == {16000} and stats["hits"] == 5 and stats["db_reads"] == 0,
      "as 5 leituras seguintes são hit com 16000; nenhuma vai ao banco")
check(rd.pttl(KEY) > TTL_MS - 1000, f"e continua assim até o TTL: faltam mais de {(TTL_MS - 1000) // 1000} s")

print("\n== 6. Mitigação: TTL curto ==")
print(f"    a mesma corrida, com TTL de {SHORT_TTL_MS} ms")
race(18000, SHORT_TTL_MS)
started = time.monotonic()
check(get_product(SHORT_TTL_MS)["price_cents"] == 17000, "logo depois da corrida o cache serve 17000")
while get_product(SHORT_TTL_MS)["price_cents"] != 18000:
    time.sleep(0.01)
stale_ms = round((time.monotonic() - started) * 1000)
print(f"    ~ o preço velho foi servido por {stale_ms} ms")
check(SHORT_TTL_MS - 50 <= stale_ms <= SHORT_TTL_MS + 700,
      "o preço velho some sozinho: a janela tem o tamanho do TTL, não é fechada")

print("\n== 7. Mitigação: versionar o valor ==")
print("    o valor leva a versão da linha; um script só grava se a versão não for menor que a da chave")
old, stored = race(19000, TTL_MS, populate=cache_set_versioned)
check(stored and cache_peek()["price_cents"] == 18000,
      "invalidando com DEL não sobra versão para comparar: o 18000 do leitor atrasado entra")
old, stored = race(20000, TTL_MS, invalidate=invalidate_with_tombstone, populate=cache_set_versioned)
left = cache_peek()
check(not stored and left.get("tombstone") and left["version"] == old["version"] + 1,
      f"invalidando com lápide (versão {left['version']}), o script recusa o 19000 de versão {old['version']}")
reset_stats()
fresh = get_product(populate=cache_set_versioned)
check(fresh["price_cents"] == 20000 and stats["misses"] == 1 and cache_peek()["price_cents"] == 20000,
      "a lápide conta como miss: o próximo leitor lê 20000 do banco e grava por cima dela")

print(f"    limite: um leitor mais lento que o TTL da lápide ({TOMBSTONE_TTL_MS} ms) não acha versão para comparar")
rd.delete(KEY)
old = db_get()  # [leitor A]   miss e SELECT: 20000
invalidate_with_tombstone(db_update(20500))  # [escritor B] UPDATE + lápide
time.sleep((TOMBSTONE_TTL_MS + 100) / 1000)
stored = cache_set_versioned(old, TTL_MS)  # [leitor A]   grava depois de a lápide expirar
check(stored and cache_peek()["price_cents"] == 20000 and db_get()["price_cents"] == 20500,
      "a lápide expirou e o 20000 atrasado entrou no cache com o banco em 20500")

print("\n== 8. Mitigação: double-delete ==")
print("    [leitor A]   GET: miss; SELECT: preço 20500")
print("    [escritor B] UPDATE preço = 21000 e DEL (primeira remoção)")
print("    [leitor A]   SET com o 20500 que tinha lido")
race(21000, TTL_MS)
check(cache_peek()["price_cents"] == 20500, "entre as duas remoções o cache serve 20500")
time.sleep(DELAY_MS / 1000)
print(f"    [escritor B] DEL de novo, {DELAY_MS} ms depois")
check(rd.delete(KEY) == 1 and get_product()["price_cents"] == 21000,
      "a segunda remoção apagou o valor velho; o próximo leitor lê 21000")
print("    limite: um leitor mais lento que o atraso grava depois da segunda remoção")
rd.delete(KEY)
old = db_get()  # [leitor A]   miss e SELECT: 21000
invalidate(db_update(22000))  # [escritor B] UPDATE + DEL
time.sleep(DELAY_MS / 1000)
removed = rd.delete(KEY)  # [escritor B] segunda remoção: não havia nada
cache_set(old, TTL_MS)  # [leitor A]   SET atrasado
check(removed == 0 and cache_peek()["price_cents"] == 21000 and db_get()["price_cents"] == 22000,
      "a segunda remoção não achou nada, e o 21000 voltou ao cache com o banco em 22000")
check(rd.pttl(KEY) > TTL_MS - 1000, "esse valor velho só sai no TTL")

rd.delete(KEY)
print(f"\nOK: {checks} conferências")
