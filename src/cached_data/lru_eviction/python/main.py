"""Expulsão por recência (LRU) · Python

Prova, nesta ordem:
  1. a política LRU em poucas linhas (capacidade 4): sai o item usado há
     mais tempo, não o que entrou primeiro;
  2. Redis com a política padrão (noeviction): memória cheia é erro OOM na
     escrita, e nenhuma chave sai;
  3. Redis com allkeys-lru: as chaves lidas por último sobrevivem e as frias
     saem, mas a escolha é aproximada (por amostragem), não exata;
  4. o mesmo com maxmemory-samples 10: a aproximação melhora;
  5. allkeys-lru com tudo gravado e lido dentro do mesmo segundo: o Redis não
     distingue quem foi usado por último;
  6. allkeys-random: ter sido lida não protege ninguém;
  7. volatile-lru sem nenhuma chave com TTL: volta o erro OOM.

ATENÇÃO: o programa troca maxmemory, maxmemory-policy e maxmemory-samples do
servidor inteiro e restaura os valores originais no fim, mesmo em erro. Rode
só no Redis descartável do docker-compose: allkeys-lru expulsa chaves de
qualquer prefixo, não só as deste exemplo.

Linhas com "~" trazem números que mudam a cada execução.

Rodar: tools/run src/cached_data/lru_eviction/python/main.py
"""

import os
import sys
import time
from collections import OrderedDict

import redis

PREFIX = "lru_eviction:"
VALUE = "x" * 1024  # 1 KiB por chave
HOT, OLD, MID, NEW = 300, 600, 600, 600
PAUSE = 1.2  # segundos; o relógio de recência do Redis conta em segundos

failed = False


def check(ok: bool, message: str) -> None:
    global failed
    failed = failed or not ok
    print(f"    {'✔' if ok else '✘'} {message}")


class LRUCache:
    """LRU em memória. O dicionário ordenado vai do menos recente ao mais recente."""

    def __init__(self, capacity: int) -> None:
        self.capacity = capacity
        self.items: OrderedDict[str, str] = OrderedDict()

    def get(self, key: str) -> str | None:
        if key not in self.items:
            return None
        self.items.move_to_end(key)  # usar é virar o mais recente
        return self.items[key]

    def put(self, key: str, value: str) -> str | None:
        """Guarda o item e devolve a chave expulsa, se houve."""
        evicted = None
        if key in self.items:
            self.items.move_to_end(key)
        elif len(self.items) >= self.capacity:
            evicted, _ = self.items.popitem(last=False)  # sai o menos recente
        self.items[key] = value
        return evicted

    def order(self) -> str:
        return " ".join(reversed(self.items))  # do mais recente ao menos recente


def in_memory() -> None:
    print("1. A política em memória: LRU com capacidade 4 (ordem: do mais recente ao menos recente)")
    cache = LRUCache(4)
    for key in "ABCD":
        cache.put(key, key.lower())
    print(f"   put A, B, C, D    ordem: {cache.order()}")
    for key in "CBA":
        cache.get(key)
    print(f"   get C, B, A       ordem: {cache.order()}")
    first = cache.put("E", "e")
    print(f"   put E             ordem: {cache.order()}    expulso: {first}")
    cache.get("B")
    second = cache.put("F", "f")
    print(f"   get B; put F      ordem: {cache.order()}    expulso: {second}")
    check(first == "D", "E entrou e D saiu: era o menos recente, embora tenha entrado depois de A, B e C")
    check(second == "C", "F entrou e C saiu: a leitura de B o salvou")
    check(cache.order() == "F B E A", "ficaram F B E A")
    check(cache.get("D") is None, "pedir D agora é miss")


r = redis.Redis(
    host=os.environ.get("REDIS_HOST", "localhost"),
    port=int(os.environ.get("REDIS_PORT", "56379")),
    decode_responses=True,
)


def key(group: str, i: int) -> str:
    return f"{PREFIX}{group}:{i}"


def clear() -> None:
    for name in r.scan_iter(match=PREFIX + "*", count=1000):
        r.unlink(name)


def setting(name: str) -> str:
    return r.config_get(name)[name]


def used_memory() -> int:
    return int(r.info("memory")["used_memory"])


def evicted_keys() -> int:
    return int(r.info("stats")["evicted_keys"])


def alive(group: str, total: int) -> int:
    return r.exists(*[key(group, i) for i in range(total)])


def start(policy: str, samples: int) -> None:
    clear()
    r.config_set("maxmemory", 0)  # sem limite enquanto os dados são carregados
    r.config_set("maxmemory-policy", policy)
    r.config_set("maxmemory-samples", samples)


def fill_until_error(policy: str) -> None:
    """Limite 1 MiB acima do uso atual; grava chaves sem TTL até o servidor recusar."""
    start(policy, 5)
    before = evicted_keys()
    r.config_set("maxmemory", used_memory() + 1024 * 1024)
    written, error = 0, ""
    while written < 5000 and not error:
        try:
            r.set(key("k", written), VALUE)
            written += 1
        except redis.exceptions.OutOfMemoryError as e:  # o prefixo OOM da resposta vira a classe da exceção
            error = f"OOM {e}"
    print("   maxmemory = memória em uso + 1 MiB; SET de 1 KiB, sem TTL, até falhar")
    print(f"   ~ escritas aceitas antes do erro: {written}")
    print(f"   erro: {error}")
    check(error == "OOM command not allowed when used memory > 'maxmemory'.", "a escrita foi recusada com o erro OOM")
    check(evicted_keys() == before and alive("k", written) == written, "nenhuma chave foi expulsa: todas as aceitas continuam lá")
    check(r.get(key("k", 0)) == VALUE, "a leitura continua funcionando com a memória cheia")


def load(policy: str, samples: int, pause: float) -> dict[str, int]:
    """Grava hot e old, depois mid, depois lê as hot. Devolve há quantos segundos cada grupo está sem uso."""
    start(policy, samples)
    for i in range(HOT):
        r.set(key("hot", i), VALUE)
    for i in range(OLD):
        r.set(key("old", i), VALUE)
    time.sleep(pause)
    for i in range(MID):
        r.set(key("mid", i), VALUE)
    time.sleep(pause)
    for i in range(HOT):
        r.get(key("hot", i))
    return {group: r.object("idletime", key(group, 0)) for group in ("old", "mid", "hot")}


def survival(policy: str, samples: int, pause: float = PAUSE) -> tuple[dict[str, int], dict[str, int]]:
    """Carrega os três grupos, enche a memória e devolve quem sobrou (em %) e a ociosidade antes da pressão."""
    idle = load(policy, samples, pause)
    for _ in range(20):  # sem pausa, a carga tem de caber num segundo do relógio do Redis: repete até caber
        if pause or idle["old"] == 0:
            break
        idle = load(policy, samples, pause)
    before = evicted_keys()
    r.config_set("maxmemory", used_memory())  # cheio: cada chave nova obriga outra a sair
    for i in range(NEW):
        r.set(key("new", i), VALUE)
    evicted = evicted_keys() - before
    left = {"hot": alive("hot", HOT), "mid": alive("mid", MID), "old": alive("old", OLD), "new": alive("new", NEW)}
    pct = {"hot": left["hot"] * 100 // HOT, "mid": left["mid"] * 100 // MID, "old": left["old"] * 100 // OLD, "new": left["new"] * 100 // NEW}
    wait = "pausa; " if pause else ""
    print(f"   grava {HOT} hot e {OLD} old; {wait}grava {MID} mid; {wait}lê as {HOT} hot")
    print(f"   ~ segundos sem uso (OBJECT IDLETIME): old {idle['old']}, mid {idle['mid']}, hot {idle['hot']}")
    print(f"   maxmemory = memória em uso; entram {NEW} chaves novas")
    print(f"   ~ expulsas pelo Redis: {evicted}")
    print(
        f"   ~ sobreviveram: hot {left['hot']}/{HOT} ({pct['hot']}%), mid {left['mid']}/{MID} ({pct['mid']}%), "
        f"old {left['old']}/{OLD} ({pct['old']}%), new {left['new']}/{NEW} ({pct['new']}%)"
    )
    return pct, idle


def lru(samples: int) -> dict[str, int]:
    pct, idle = survival("allkeys-lru", samples)
    check(idle["old"] > idle["mid"] > idle["hot"], "antes da pressão: old está há mais tempo sem uso que mid, e mid que hot")
    check(pct["hot"] >= 95 and pct["new"] >= 95, "as lidas por último (hot) e as recém-gravadas (new) sobrevivem: 95% ou mais")
    check(pct["mid"] - pct["old"] >= 20, "entre as nunca lidas, as mais antigas (old) saem bem mais que as mid")
    check(0 < pct["old"] and pct["mid"] < 100, "é aproximado: um LRU exato teria tirado todas as old antes da primeira mid")
    return pct


def main() -> None:
    print("Expulsão por recência (LRU)\n")
    in_memory()

    original = {name: setting(name) for name in ("maxmemory", "maxmemory-policy", "maxmemory-samples")}
    try:
        print("\n2. Redis sem expulsão: maxmemory-policy noeviction")
        print(f"   configuração encontrada: maxmemory {original['maxmemory']}, "
              f"maxmemory-policy {original['maxmemory-policy']}, maxmemory-samples {original['maxmemory-samples']}")
        fill_until_error("noeviction")

        print("\n3. Redis com maxmemory-policy allkeys-lru (maxmemory-samples 5)")
        five = lru(5)

        print("\n4. allkeys-lru com maxmemory-samples 10")
        ten = lru(10)
        check(ten["old"] < five["old"], "com 10 amostras sobram menos old do que com 5: mais perto do LRU exato")

        print("\n5. allkeys-lru sem as pausas: tudo gravado e lido dentro do mesmo segundo")
        same, idle = survival("allkeys-lru", 5, pause=0)
        check(idle["old"] == 0, "os três grupos foram gravados e lidos no mesmo segundo do relógio do Redis")
        check(same["hot"] <= 90 and abs(same["hot"] - same["old"]) <= 15, "dentro do mesmo segundo a recência não conta: hot sai na mesma proporção que old")

        print("\n6. Redis com maxmemory-policy allkeys-random")
        rnd, _ = survival("allkeys-random", 5)
        check(rnd["hot"] <= 90 and abs(rnd["hot"] - rnd["old"]) <= 15, "ter sido lida não protege: hot e old sobrevivem na mesma proporção")

        print("\n7. Redis com maxmemory-policy volatile-lru e nenhuma chave com TTL")
        fill_until_error("volatile-lru")
    finally:
        for name, value in original.items():
            r.config_set(name, value)
        clear()

    print("\n8. Limpeza")
    check(all(setting(name) == value for name, value in original.items()), "configuração original do Redis restaurada")
    check(next(r.scan_iter(match=PREFIX + "*"), None) is None, f"nenhuma chave {PREFIX}* ficou no servidor")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
