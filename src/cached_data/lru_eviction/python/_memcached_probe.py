"""Sonda: quem o Memcached expulsa quando a memória enche · Python

Arquivo de apoio: não entra no tools/verify. A expulsão do Memcached é por
classe de slab e depende de como as páginas de memória já estão distribuídas
entre as classes, então o resultado só se repete numa instância recém-iniciada
e sem outros dados. A sonda se recusa a rodar se a instância não estiver vazia.

O que ela faz, três vezes (lendo as chaves "hot" 2, 1 e 0 vezes):
  1. grava uma chave pequena, de 1 byte, que nunca mais é lida;
  2. grava 100 chaves "hot" e depois 300 "cold", com valores de 64 KiB;
  3. lê as "hot" o número de vezes da rodada;
  4. grava chaves novas de 64 KiB até o servidor contar 300 expulsões;
  5. conta quantas "hot" e "cold" ainda existem e se a chave pequena, a mais
     antiga de todas, continua lá.

Entre as rodadas, apaga tudo com flush_all e espera o servidor devolver as
páginas ao estoque comum.

Rodar:
  docker compose restart memcached
  uv run src/cached_data/lru_eviction/python/_memcached_probe.py
"""

import os
import sys
import time

from pymemcache.client.base import Client

PREFIX = "lru_eviction:"
VALUE = b"x" * 64 * 1024
HOT, COLD = 100, 300

client = Client(
    (os.environ.get("MEMCACHED_HOST", "localhost"), int(os.environ.get("MEMCACHED_PORT", "51211"))),
    default_noreply=False,
)


def stat(name: str) -> int:
    return int(client.stats()[name.encode()])


def alive(group: str, total: int) -> int:
    return sum(client.get(f"{PREFIX}{group}:{i}") is not None for i in range(total))


def probe(hot_reads: int) -> None:
    before = stat("evictions")
    client.set(f"{PREFIX}tiny", b"t")
    for i in range(HOT):
        client.set(f"{PREFIX}hot:{i}", VALUE)
    for i in range(COLD):
        client.set(f"{PREFIX}cold:{i}", VALUE)
    for _ in range(hot_reads):
        for i in range(HOT):
            client.get(f"{PREFIX}hot:{i}")
    written = 0
    while stat("evictions") - before < COLD:
        for _ in range(10):
            client.set(f"{PREFIX}new:{written}", VALUE)
            written += 1
    evictions = stat("evictions") - before
    tiny = "continua lá" if client.get(f"{PREFIX}tiny") is not None else "foi expulsa"
    print(
        f"   hot lidas {hot_reads}x: {written} chaves novas, {evictions} expulsões; "
        f"sobreviveram hot {alive('hot', HOT)}/{HOT}, cold {alive('cold', COLD)}/{COLD}; a chave pequena {tiny}"
    )


def reset() -> None:
    """Apaga tudo e espera as páginas voltarem ao estoque comum do servidor."""
    client.flush_all()
    deadline = time.time() + 60
    while stat("slab_global_page_pool") < 50 and time.time() < deadline:
        time.sleep(0.5)


if stat("curr_items") != 0 or stat("evictions") != 0:
    sys.exit("a sonda só roda numa instância recém-iniciada e vazia: docker compose restart memcached")

version = client.version().decode()
print(f"Memcached {version}, limite de {stat('limit_maxbytes') // 1024 // 1024} MiB, valores de 64 KiB")
for reads in (2, 1, 0):
    probe(reads)
    reset()
