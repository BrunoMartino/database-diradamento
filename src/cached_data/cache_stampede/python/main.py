"""Cache stampede · Python (redis-py + pymemcache + psycopg, threads)

Uma chave quente expira e 50 requisições simultâneas dão miss ao mesmo tempo.
O programa conta quantas consultas chegam ao PostgreSQL sem proteção e com
cada mitigação: lock de recomputação (esperando ou servindo o valor velho),
refresh antecipado, jitter no TTL e cache negativo. A contagem é feita no
banco: a função cs_load_report avança a sequence cs_db_calls a cada chamada.

Concorrência: uma thread por requisição, cada uma com a própria conexão ao
PostgreSQL, largando juntas de uma barreira.

Rodar: tools/run src/cached_data/cache_stampede/python/main.py
"""

import os
import random
import statistics
import sys
import threading
import time
import uuid
from collections import Counter

import psycopg
import redis
from pymemcache.client.base import Client as Memcached

N = 50  # requisições simultâneas
QUERY_S = 0.4  # quanto custa a consulta cara
TTL_MS = 30_000  # TTL do valor no cache
LOCK_TTL_MS = 5_000  # expiração do lock: maior que o tempo de recalcular
EARLY_TTL_MS = 5_000  # seção 4: TTL da chave...
REFRESH_BELOW_MS = 2_000  # ...que é renovada quando faltar menos que isto
ALMOST_EXPIRED_MS = 1_500  # ...e quanto falta para ela expirar quando as requisições chegam
KEYS = 200  # seção 5: chaves gravadas no mesmo instante
BASE_TTL_MS, JITTER_MS, TICK_MS = 600, 300, 50
NEGATIVE_TTL_MS = 1_000  # seção 6: TTL curto do "não existe"

KEY = "cache_stampede:report:1"
FRESH = KEY + ":fresh"  # enquanto existir, o valor de KEY é considerado novo
LOCK = "cache_stampede:lock:report:1"
MISSING_KEY = "cache_stampede:report:999"
MC_LOCK = "cache_stampede_lock"

PG = dict(
    host=os.environ.get("PG_HOST", "localhost"),
    port=int(os.environ.get("PG_PORT", "55432")),
    user="lab",
    password="lab",
    dbname="lab",
    autocommit=True,
)
MC = (os.environ.get("MEMCACHED_HOST", "localhost"), int(os.environ.get("MEMCACHED_PORT", "51211")))
pg = psycopg.connect(**PG)
rd = redis.Redis(
    host=os.environ.get("REDIS_HOST", "localhost"),
    port=int(os.environ.get("REDIS_PORT", "56379")),
    decode_responses=True,
)

checks = 0


def check(ok: bool, msg: str) -> None:
    global checks
    if not ok:
        print(f"    ✘ não confere: {msg}")
        sys.exit(1)
    checks += 1
    print(f"    ✔ {msg}")


# ---- banco: a consulta cara, contada no próprio banco ----------------------

def load_report(conn, report_id: int = 1, seconds: float = QUERY_S) -> str | None:
    return conn.execute("SELECT cs_load_report(%s, %s)", (report_id, seconds)).fetchone()[0]


def db_calls() -> int:
    """Quantas consultas chegaram ao banco desde a última contagem."""
    count = pg.execute("SELECT CASE WHEN is_called THEN last_value ELSE 0 END FROM cs_db_calls").fetchone()[0]
    pg.execute("SELECT setval('cs_db_calls', 1, false)")
    return count


# ---- as estratégias: cada uma devolve (de onde veio, valor) ----------------

def unprotected(conn) -> tuple[str, str]:
    value = rd.get(KEY)
    if value is not None:
        return "cache", value
    value = load_report(conn)
    rd.set(KEY, value, px=TTL_MS)
    return "banco", value


def acquire() -> str | None:
    """Lock de recomputação: SET NX com expiração. Devolve o token de quem ganhou."""
    token = uuid.uuid4().hex
    return token if rd.set(LOCK, token, nx=True, px=LOCK_TTL_MS) else None


# Só apaga o lock se ele ainda for de quem pede (o token confere).
RELEASE = rd.register_script("""
if redis.call('GET', KEYS[1]) == ARGV[1] then
  return redis.call('DEL', KEYS[1])
end
return 0
""")


def recompute(conn, token: str, ttl_ms: int = TTL_MS, fresh_ms: int | None = None) -> str:
    """Só quem tem o lock chega aqui: consulta o banco, grava no cache e libera."""
    value = load_report(conn)
    rd.set(KEY, value, px=ttl_ms)
    if fresh_ms:
        rd.set(FRESH, 1, px=fresh_ms)
    RELEASE(keys=[LOCK], args=[token])
    return value


def lock_and_wait(conn) -> tuple[str, str]:
    value = rd.get(KEY)
    if value is not None:
        return "cache", value
    token = acquire()
    if token:
        return "banco", recompute(conn, token)
    deadline = time.monotonic() + LOCK_TTL_MS / 1000
    while time.monotonic() < deadline:  # perdeu o lock: espera o valor aparecer
        time.sleep(0.02)
        value = rd.get(KEY)
        if value is not None:
            return "espera", value
    return "banco", load_report(conn)  # o dono do lock sumiu: vai ao banco


def lock_and_serve_stale(conn) -> tuple[str, str]:
    value, fresh = rd.mget(KEY, FRESH)
    if value is not None and fresh is not None:
        return "cache", value
    token = acquire()
    if token:
        return "banco", recompute(conn, token, fresh_ms=TTL_MS // 2)
    if value is not None:
        return "velho", value  # perdeu o lock: responde com o que tem
    return lock_and_wait(conn)


def early_refresh(conn) -> tuple[str, str]:
    pipe = rd.pipeline()
    pipe.get(KEY)
    pipe.pttl(KEY)
    value, remaining = pipe.execute()
    if value is None:
        return lock_and_wait(conn)
    if remaining < REFRESH_BELOW_MS:
        token = acquire()
        if token:  # um só renova, antes de a chave expirar
            return "banco", recompute(conn, token, ttl_ms=EARLY_TTL_MS)
    return "cache", value


def find(report_id: int, negative: bool) -> str | None:
    """Busca por id; com negative=True, o "não existe" também vai para o cache."""
    key = f"cache_stampede:report:{report_id}"
    value = rd.get(key)
    if value is not None:
        return value or None  # string vazia é o "não existe" cacheado
    value = load_report(pg, report_id, 0)
    if value is not None:
        rd.set(key, value, px=TTL_MS)
    elif negative:
        rd.set(key, "", px=NEGATIVE_TTL_MS)
    return value


def memcached_lock(_conn) -> tuple[str, str]:
    # add só grava se a chave não existir. Sem noreply=False o pymemcache não
    # espera a resposta e devolve True para todo mundo.
    won = Memcached(MC).add(MC_LOCK, "token", expire=5, noreply=False)
    return ("ganhou" if won else "já existe"), ""


# ---- concorrência ----------------------------------------------------------

conns = [psycopg.connect(**PG) for _ in range(N)]


def simultaneous(request) -> list[tuple[str, str, float]]:
    """N requisições ao mesmo tempo. Devolve (de onde veio, valor, milissegundos) de cada uma."""
    results = [None] * N
    barrier = threading.Barrier(N)

    def worker(i: int) -> None:
        barrier.wait()
        started = time.perf_counter()
        source, value = request(conns[i])
        results[i] = (source, value, (time.perf_counter() - started) * 1000)

    threads = [threading.Thread(target=worker, args=(i,)) for i in range(N)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    return results


def count(results, source: str) -> int:
    return sum(1 for result in results if result[0] == source)


def median_ms(results, source: str) -> float:
    return statistics.median(result[2] for result in results if result[0] == source)


def expire_hot_key() -> None:
    rd.set(KEY, "report v1", px=100)
    rd.delete(FRESH, LOCK)
    time.sleep(0.15)
    db_calls()


def expiry_peak(jitter: bool) -> tuple[int, int, int, int]:
    """Grava KEYS chaves no mesmo instante e lê todas a cada TICK_MS; cada miss é uma consulta.

    Devolve quantas chaves expiram no intervalo mais cheio (pelo PEXPIRETIME de cada uma), o
    maior número de consultas numa leitura, quantas leituras tiveram miss e o total de consultas.
    """
    ids = list(range(1, KEYS + 1))
    keys = [f"cache_stampede:jitter:{i}" for i in ids]
    seconds, micros = rd.time()
    now_ms = seconds * 1000 + micros // 1000
    pipe = rd.pipeline()
    for key in keys:
        ttl_ms = BASE_TTL_MS + (random.randint(-JITTER_MS, JITTER_MS) if jitter else 0)
        pipe.set(key, "v", pxat=now_ms + ttl_ms)  # expiração absoluta: mesmo TTL, mesmo milissegundo
    pipe.execute()
    pipe = rd.pipeline()
    for key in keys:
        pipe.pexpiretime(key)
    slots = Counter((expires_at - now_ms) // TICK_MS for expires_at in pipe.execute())
    per_tick = []
    started = time.monotonic()
    for tick in range(1, (BASE_TTL_MS + JITTER_MS) // TICK_MS + 4):
        time.sleep(max(0, started + tick * TICK_MS / 1000 - time.monotonic()))
        missing = [i for i, value in zip(ids, rd.mget(keys)) if value is None]
        if missing:
            pg.execute("SELECT count(cs_load_report(id, 0)) FROM unnest(%s::int[]) AS id", (missing,))
            pipe = rd.pipeline()
            for i in missing:
                pipe.set(keys[i - 1], "v", px=TTL_MS)
            pipe.execute()
            per_tick.append(len(missing))
    rd.delete(*keys)
    return max(slots.values()), max(per_tick), len(per_tick), db_calls()


# ---- preparação ------------------------------------------------------------

pg.execute("DROP TABLE IF EXISTS cs_reports")
pg.execute("DROP SEQUENCE IF EXISTS cs_db_calls")
pg.execute("CREATE TABLE cs_reports (id int PRIMARY KEY, body text NOT NULL)")
pg.execute("INSERT INTO cs_reports SELECT g, 'report v1' FROM generate_series(1, %s) g", (KEYS,))
pg.execute("CREATE SEQUENCE cs_db_calls")  # contador: não bloqueia e não espera commit
pg.execute("""
CREATE OR REPLACE FUNCTION cs_load_report(p_id int, p_seconds float) RETURNS text AS $$
DECLARE
    v_body text;
BEGIN
    PERFORM nextval('cs_db_calls');  -- conta a consulta
    PERFORM pg_sleep(p_seconds);     -- a parte cara
    SELECT body INTO v_body FROM cs_reports WHERE id = p_id;
    RETURN v_body;                   -- NULL quando o id não existe
END;
$$ LANGUAGE plpgsql
""")
rd.delete(KEY, FRESH, LOCK, MISSING_KEY)
Memcached(MC).delete(MC_LOCK)

print("Cache stampede · Redis + Memcached + PostgreSQL")

print("\n== 1. Sem proteção: a chave quente expira e todos vão ao banco ==")
print(f"    {N} requisições simultâneas; a consulta leva {QUERY_S * 1000:.0f} ms")
expire_hot_key()
results = simultaneous(unprotected)
check(count(results, "banco") == N and db_calls() == N,
      f"as {N} deram miss e as {N} foram ao banco: {N} consultas para o mesmo valor")

print("\n== 2. Lock de recomputação: um recalcula, os outros esperam ==")
expire_hot_key()
results = simultaneous(lock_and_wait)
check(count(results, "banco") == 1 and count(results, "espera") + count(results, "cache") == N - 1,
      f"1 requisição ganhou o lock (SET NX PX) e foi ao banco; as outras {N - 1} esperaram e leram do cache")
check(db_calls() == 1, f"1 consulta ao banco em vez de {N}")
print(f"    ~ quem esperou respondeu em {median_ms(results, 'espera'):.0f} ms (mediana)")
rd.set(LOCK, "dono que morreu", nx=True, px=400)
blocked = acquire() is None
time.sleep(0.5)
token = acquire()
check(blocked and token is not None,
      "o lock expira: quem ganhou morreu sem liberar e, passados os 400 ms da expiração, outro consegue o lock")
check(RELEASE(keys=[LOCK], args=["dono que morreu"]) == 0 and rd.get(LOCK) == token,
      "o dono antigo tenta liberar com o token dele: o script não apaga o lock do novo dono")
RELEASE(keys=[LOCK], args=[token])

print("\n== 3. Lock de recomputação: os outros servem o valor velho ==")
pg.execute("UPDATE cs_reports SET body = 'report v2' WHERE id = 1")
rd.set(KEY, "report v1", px=TTL_MS)  # o valor continua no cache, mas FRESH já expirou
rd.delete(FRESH)
db_calls()
results = simultaneous(lock_and_serve_stale)
check(count(results, "banco") == 1 and count(results, "velho") + count(results, "cache") == N - 1,
      f"1 requisição recalculou; as outras {N - 1} responderam sem esperar")
check(db_calls() == 1 and rd.get(KEY) == "report v2", "1 consulta ao banco, e o cache ficou com o valor novo")
stale = [result for result in results if result[0] == "velho"]
check(len(stale) > 0 and all(result[1] == "report v1" for result in stale),
      "quem não esperou recebeu 'report v1', o valor velho")
print(f"    ~ {len(stale)} receberam o valor velho em {median_ms(results, 'velho'):.0f} ms (mediana); "
      f"quem recalculou levou {median_ms(results, 'banco'):.0f} ms")

print("\n== 4. Refresh antecipado: renovar antes de expirar ==")
print(f"    TTL de {EARLY_TTL_MS} ms; quem lê com menos de {REFRESH_BELOW_MS} ms restantes tenta renovar")
rd.set(KEY, "report v2", px=ALMOST_EXPIRED_MS)
print(f"    a chave está a {ALMOST_EXPIRED_MS} ms de expirar")
db_calls()
results = simultaneous(early_refresh)
check(count(results, "banco") == 1 and count(results, "cache") == N - 1 and db_calls() == 1,
      f"1 requisição renovou a chave (1 consulta); as outras {N - 1} foram hit e nenhuma deu miss")
results = simultaneous(early_refresh)
check(rd.pttl(KEY) > REFRESH_BELOW_MS and count(results, "cache") == N and db_calls() == 0,
      f"a chave voltou a ter mais de {REFRESH_BELOW_MS} ms: outras {N} requisições, {N} hits e 0 consultas")

print("\n== 5. Jitter no TTL: expirações espalhadas ==")
print(f"    {KEYS} chaves gravadas no mesmo instante e lidas a cada {TICK_MS} ms; cada miss é uma consulta")
fullest, peak, reads, total = expiry_peak(jitter=False)
check(fullest == KEYS and peak == KEYS and reads == 1 and total == KEYS,
      f"TTL de {BASE_TTL_MS} ms para todas: as {KEYS} expiram no mesmo intervalo e viram {KEYS} consultas numa leitura só")
fullest, peak, reads, total = expiry_peak(jitter=True)
print(f"    ~ TTL de {BASE_TTL_MS} ± {JITTER_MS} ms: no máximo {fullest} chaves expiram no mesmo intervalo; "
      f"pico de {peak} consultas numa leitura, em {reads} leituras com miss")
check(fullest <= KEYS // 2 and total == KEYS,
      f"com jitter, menos da metade das chaves expira no mesmo intervalo; o total continua {KEYS} consultas")

print("\n== 6. Cache negativo: cachear o \"não existe\" ==")
found = [find(999, negative=False) for _ in range(20)]
check(found == [None] * 20 and db_calls() == 20,
      "sem cache negativo: 20 buscas por um id que não existe, 20 consultas ao banco")
found = [find(999, negative=True) for _ in range(20)]
check(found == [None] * 20 and db_calls() == 1,
      f"com cache negativo (TTL de {NEGATIVE_TTL_MS} ms): 20 buscas, 1 consulta")
pg.execute("INSERT INTO cs_reports VALUES (999, 'report 999')")
check(find(999, negative=True) is None and db_calls() == 0,
      "a linha é criada no banco e o cache continua respondendo \"não existe\"")
time.sleep((NEGATIVE_TTL_MS + 100) / 1000)
check(find(999, negative=True) == "report 999", "passado o TTL curto, a busca encontra a linha")

print("\n== 7. Memcached: add como lock de recomputação ==")
results = simultaneous(memcached_lock)
check(count(results, "ganhou") == 1 and count(results, "já existe") == N - 1,
      f"{N} tentativas simultâneas de add na mesma chave: 1 ganhou, {N - 1} receberam \"já existe\"")

rd.delete(KEY, FRESH, LOCK, MISSING_KEY)
Memcached(MC).delete(MC_LOCK)
print(f"\nOK: {checks} conferências")
