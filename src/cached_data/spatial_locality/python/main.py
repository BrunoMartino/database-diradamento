"""Localidade espacial · Python

Num miss, a aplicação já pagou a viagem ao banco. Este exemplo compara três
formas de aproveitá-la, com o PostgreSQL como fonte e o Redis como cache:

  só o pedido            traz a linha pedida e mais nada
  pedido ± 2 vizinhos    pediu o 100, traz 98 a 102
  pedido + 4 seguintes   pediu o 100, traz 100 a 104

e dois padrões de acesso, com 100 leituras cada:

  sequencial   ids 1000 a 1099 em ordem: a aposta nos vizinhos paga
  aleatório    100 ids sorteados entre 1 e 10000: a aposta falha

O resultado sai em contadores, não em tempo: idas ao banco, linhas trazidas,
hits, chaves que ficaram no cache e quantas delas ninguém leu.

Rodar: tools/run src/cached_data/spatial_locality/python/main.py
"""

import os
import sys

import psycopg
import redis

TABLE = "spatial_locality_items"
PREFIX = "spatial_locality:"
TTL = 60  # segundos
ROWS = 10_000
READS = 100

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
cache = redis.Redis(
    host=os.environ.get("REDIS_HOST", "localhost"),
    port=int(os.environ.get("REDIS_PORT", "56379")),
    decode_responses=True,
)


def cached_keys() -> list[str]:
    return list(cache.scan_iter(match=PREFIX + "*", count=1000))


def clear() -> None:
    for name in cached_keys():
        cache.unlink(name)


def random_ids() -> list[int]:
    """Gerador congruente linear (MINSTD) com semente fixa: a mesma sequência nas quatro linguagens."""
    ids, state = [], 42
    for _ in range(READS):
        state = state * 48271 % 2147483647
        ids.append(state % ROWS + 1)
    return ids


def run(ids: list[int], before: int, after: int) -> dict[str, int]:
    """Lê os ids pelo cache; em cada miss traz do banco o intervalo [id - before, id + after]."""
    clear()
    stats = {"trips": 0, "rows": 0, "hits": 0}
    for item in ids:
        if cache.get(f"{PREFIX}{item}") is not None:
            stats["hits"] += 1
            continue
        rows = db.execute(
            f"SELECT id, payload FROM {TABLE} WHERE id BETWEEN %s AND %s", (item - before, item + after)
        ).fetchall()
        stats["trips"] += 1
        stats["rows"] += len(rows)
        pipe = cache.pipeline(transaction=False)  # todas as linhas numa viagem só ao cache
        for row_id, payload in rows:
            pipe.set(f"{PREFIX}{row_id}", payload, ex=TTL)
        pipe.execute()
    stats["cached"] = len(cached_keys())
    stats["unread"] = stats["cached"] - len(set(ids))  # no cache, mas ninguém pediu
    return stats


def line(label: str, s: dict[str, int]) -> None:
    print(
        f"   {label}  idas ao banco {s['trips']:3d} · linhas trazidas {s['rows']:3d} · hits {s['hits']:3d}"
        f" · chaves no cache {s['cached']:3d} · nunca lidas {s['unread']:3d}"
    )


def scenario(ids: list[int]) -> tuple[dict[str, int], dict[str, int], dict[str, int]]:
    exact, around, ahead = run(ids, 0, 0), run(ids, 2, 2), run(ids, 0, 4)
    line("só o pedido          ", exact)
    line("pedido ± 2 vizinhos  ", around)
    line("pedido + 4 seguintes ", ahead)
    return exact, around, ahead


def main() -> None:
    db.execute(f"DROP TABLE IF EXISTS {TABLE}")
    db.execute(f"CREATE TABLE {TABLE} (id int PRIMARY KEY, payload text NOT NULL)")
    db.execute(f"INSERT INTO {TABLE} SELECT i, 'item ' || i FROM generate_series(1, {ROWS}) AS i")
    try:
        print("Localidade espacial: o que trazer junto num miss\n")
        print(f"Fonte: {TABLE}, {ROWS} linhas no PostgreSQL. Cache: Redis. {READS} leituras por cenário.\n")

        print("1. Acesso sequencial: ids 1000 a 1099, em ordem")
        exact, around, ahead = scenario(list(range(1000, 1000 + READS)))
        check(exact["trips"] == 100 and exact["hits"] == 0, "só o pedido: toda leitura é miss, 100 idas ao banco")
        check(around["trips"] == 34 and around["hits"] == 66, "± 2 vizinhos: 34 idas, 1 a cada 3 leituras; as outras 66 viraram hit")
        check(around["rows"] == 170 and around["cached"] == 104, "mas dos 5 trazidos por ida só 3 eram novos: 170 linhas para 104 chaves")
        check(ahead["trips"] == 20 and ahead["rows"] == 100 and ahead["unread"] == 0, "+ 4 seguintes: 20 idas, 100 linhas, nenhuma sobra; a janela olha para onde a leitura vai")

        print("\n2. Acesso aleatório: 100 ids sorteados entre 1 e 10000 (semente fixa)")
        exact, around, ahead = scenario(random_ids())
        check(exact["trips"] == 100 and exact["cached"] == 100, "só o pedido: 100 idas, 100 chaves, todas lidas")
        check(around["trips"] == 96 and around["hits"] == 4, "± 2 vizinhos: 96 idas; em 100 leituras, só 4 acharam um vizinho já trazido")
        check(around["rows"] == 480 and around["unread"] == 376, "para poupar 4 idas vieram 480 linhas: 376 das 476 chaves no cache nunca foram lidas")
        check(ahead["trips"] == 98 and ahead["unread"] == 379, "+ 4 seguintes: 98 idas e 379 chaves nunca lidas; sem padrão, nenhuma janela acerta")
    finally:
        clear()
        db.execute(f"DROP TABLE IF EXISTS {TABLE}")

    print("\n3. Limpeza")
    check(not cached_keys(), f"nenhuma chave {PREFIX}* ficou no Redis")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
