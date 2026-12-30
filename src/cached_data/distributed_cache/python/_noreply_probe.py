"""Sonda: o padrão do pymemcache não espera o servidor confirmar a escrita · Python

Arquivo de apoio: não entra no tools/verify, porque o resultado depende de
uma corrida e o número muda a cada execução.

Por padrão, set e delete do pymemcache vão com "noreply": o cliente manda o
comando e segue sem esperar a resposta. Duas conexões, como duas instâncias
da aplicação: A guarda uma chave, apaga, e B lê logo em seguida. Com noreply,
parte das leituras de B chega ao servidor antes do DELETE de A e ainda acha
o valor apagado. Com default_noreply=False isso não acontece.

Rodar: uv run src/cached_data/distributed_cache/python/_noreply_probe.py
"""

import os

from pymemcache.client.base import Client

KEY = "distributed_cache:noreply_probe"
ROUNDS = 1000
address = (os.environ.get("MEMCACHED_HOST", "localhost"), int(os.environ.get("MEMCACHED_PORT", "51211")))

for noreply in (True, False):
    a, b = Client(address, default_noreply=noreply), Client(address, default_noreply=noreply)
    stale = 0
    for _ in range(ROUNDS):
        a.set(KEY, "old", noreply=False)
        a.delete(KEY)  # com o padrão da conexão
        stale += b.get(KEY) is not None
    print(f"default_noreply={noreply}: B leu o valor apagado em {stale} de {ROUNDS} tentativas")
    a.delete(KEY, noreply=False)
