# Expulsão por recência (LRU) — Cached data

## Intenção

*Decidir o que sai quando o cache enche: fica o que foi usado há pouco, sai o que está há mais tempo sem uso.*

---

## Regra de conduta

### O que fazer

- Dê ao cache uma política de expulsão. A capacidade do cache é finita: quando ele enche e algo novo precisa entrar, alguma coisa tem que ser **expulsa**, e a política de expulsão decide a taxa de hit.
- Parta da política clássica, o **LRU (Least Recently Used)**: sai o item usado há mais tempo, na suposição de que recência é o melhor preditor de uso futuro. O que é acessado com frequência fica "quente" e merece permanecer; o que esfriou pode sair.
- No Redis, configure a expulsão: ela não vem ligada. O padrão do Redis 7.4 é `maxmemory-policy noeviction`, em que nenhuma chave sai e a escrita que não cabe é recusada com erro `OOM` ([`python/main.py`](./python/main.py)).
- Não conte com LRU exato no Redis. O `allkeys-lru` escolhe por amostragem: nenhuma chave lida por último saiu, mas de 17% a 21% das mais antigas sobreviveram no lugar de chaves mais novas ([`python/main.py`](./python/main.py)).
- Trate espacial e temporal como dois eixos da mesma decisão: o que trazer junto num miss ([`spatial_locality`](../spatial_locality)) e o que expulsar quando encher.

### Como fazer

- **Em memória.** Guarde os itens do menos recente ao mais recente: ler um item o move para o fim, e o que sai é sempre o primeiro. Trecho de [`python/main.py`](./python/main.py); o mesmo está em [`go/main.go`](./go/main.go), [`php/main.php`](./php/main.php) e [`ts/main.ts`](./ts/main.ts):

  ```python
  def put(self, key: str, value: str) -> str | None:
      """Guarda o item e devolve a chave expulsa, se houve."""
      evicted = None
      if key in self.items:
          self.items.move_to_end(key)
      elif len(self.items) >= self.capacity:
          evicted, _ = self.items.popitem(last=False)  # sai o menos recente
      self.items[key] = value
      return evicted
  ```

- **No Redis.** Defina `maxmemory` (o limite; `0` é sem limite) e `maxmemory-policy allkeys-lru`. O `maxmemory-samples` (5 por padrão) regula a aproximação: com 10, sobreviveram de 7% a 12% das chaves mais antigas, em vez de 17% a 21% ([`python/main.py`](./python/main.py)).
- **Trate o erro `OOM` na escrita.** Com `noeviction`, ou com `volatile-lru` sem nenhuma chave com TTL, o `SET` que não cabe volta com `OOM command not allowed when used memory > 'maxmemory'.`, e a leitura continua funcionando. Como o erro chega em cada cliente está na tabela por linguagem, abaixo.

### Quando fazer

- Quando recência prevê reuso: dado usado recentemente tende a ser usado de novo em breve. O preço é expulsar algo que voltaria a ser usado.
- No Redis, só conte com a recência entre acessos feitos em segundos diferentes. Com tudo gravado e lido dentro do mesmo segundo, o `allkeys-lru` não distinguiu ninguém: as chaves lidas por último saíram na mesma proporção das outras, como no `allkeys-random` ([`python/main.py`](./python/main.py)).
- No Memcached, não conte com uma leitura só para proteger a chave. Lidas 1 vez, as 100 chaves `hot` foram expulsas; lidas 2 vezes, as 100 sobreviveram (sonda manual [`python/_memcached_probe.py`](./python/_memcached_probe.py)).

### Quando pedir autorização ao desenvolvedor

- Antes de mudar `maxmemory` ou `maxmemory-policy` de um Redis em uso: a configuração vale para o servidor inteiro, e o `allkeys-lru` expulsa chave de qualquer prefixo, não só as da aplicação que configurou.
- Antes de rodar os programas desta pasta fora do Redis descartável do `docker-compose.yml`: eles trocam a configuração do servidor e só a restauram no fim.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## 3. Cache temporal: recência e LRU

A outra aposta é sobre o **tempo**: dado usado recentemente tende a ser usado de novo em breve. O que é acessado com frequência fica "quente" e merece permanecer; o que esfriou pode sair.

O problema: a capacidade do cache é finita. Quando ele enche e algo novo precisa entrar, alguma coisa tem que ser **expulsa**, e a política de expulsão decide a taxa de hit. A clássica é o **LRU (Least Recently Used)**: sai o item usado há mais tempo, na suposição de que recência é o melhor preditor de uso futuro.

```mermaid
flowchart LR
    subgraph Cache["Cache cheio (ordem de uso)"]
        A["A<br/>usado agora"] --- B["B"] --- C["C"] --- D["D<br/>menos recente"]
    end
    E[Novo item E] -->|precisa entrar| D
    D -->|expulso| X[Fora]
```

> Complemento, medido em [`python/main.py`](./python/main.py): o programa monta o estado do diagrama num LRU em memória de capacidade 4 e, quando E entra, quem sai é D. D entrou depois de A, B e C; o que o deixou para trás foram as leituras de C, B e A.

O exemplo são os caches **L1/L2/L3 da CPU**: camadas cada vez maiores e mais lentas, todas explorando localidade temporal (e também espacial, trazendo linhas de cache inteiras). O mesmo princípio rege o buffer pool do banco e o `maxmemory-policy` do Redis, onde `allkeys-lru` é uma das políticas de expulsão disponíveis. No Redis 7.4 o padrão é `noeviction`: nenhuma chave sai, e a escrita que não cabe é recusada com erro `OOM`. O `allkeys-lru` é aproximado por amostragem: com a configuração padrão, nenhuma chave lida por último saiu, e de 17% a 21% das mais antigas sobreviveram no lugar de chaves mais novas ([`python/main.py`](./python/main.py)).

Espacial e temporal não competem, são dois eixos da mesma decisão:

| Eixo | Aposta | Pergunta que responde |
|---|---|---|
| [Espacial](../spatial_locality) | Vizinhos serão pedidos | O que trazer junto num miss? |
| Temporal (LRU) | Recente será repetido | O que expulsar quando encher? |

---

## O que os exemplos provam

Complemento ao texto acima. Um programa por linguagem implementa o LRU em memória e depois enche um Redis 7.4 com limite de memória, uma política de cada vez, contando quem sobrevive. As linhas com `~` trazem números que mudam a cada execução, porque a amostragem do Redis é aleatória; o resto da saída é idêntico nas quatro linguagens.

O experimento no Redis grava 300 chaves `hot` e 600 `old`, de 1 KiB cada; depois de uma pausa de 1,2 s, 600 `mid`; depois de outra pausa, lê as 300 `hot`. Em seguida fixa `maxmemory` na memória em uso e grava 600 chaves `new`: cada uma obriga outra a sair. Um LRU exato expulsaria as 600 `old` e mais ninguém. Sobreviventes de cada grupo, do menor ao maior valor em 20 execuções (5 de cada linguagem):

| Rodada | `hot` (lidas por último) | `mid` | `old` (as mais antigas) | `new` |
| --- | --- | --- | --- | --- |
| `allkeys-lru`, 5 amostras (padrão) | 100% | 75% a 79% | 17% a 21% | 100% |
| `allkeys-lru`, 10 amostras | 100% | 84% a 89% | 7% a 12% | 100% |
| `allkeys-lru`, sem as pausas (tudo no mesmo segundo) | 62% a 71% | 61% a 68% | 65% a 72% | 74% a 83% |
| `allkeys-random` | 63% a 71% | 63% a 68% | 63% a 69% | 77% a 82% |

O que muda de uma linguagem para outra:

| | Estrutura do LRU em memória | Como chega o erro `OOM` do Redis |
| --- | --- | --- |
| Go (`go-redis`) | `container/list` (lista duplamente ligada) e um `map` da chave para o nó | `error` com o texto inteiro da resposta |
| Python (`redis`) | `collections.OrderedDict` | Exceção `redis.exceptions.OutOfMemoryError`; o prefixo `OOM` vira a classe e some da mensagem |
| PHP (`phpredis`) | O próprio array, que guarda a ordem de inserção | `RedisException` com o texto inteiro |
| TypeScript (`node-redis`) | `Map`, que guarda a ordem de inserção | `ErrorReply` com o texto inteiro |

Redis × Memcached. A coluna do Memcached vem de uma sonda manual, fora do `tools/verify` porque a prova só se repete numa instância recém-iniciada e vazia:

| | Redis 7.4 | Memcached 1.6 |
| --- | --- | --- |
| Cache cheio, com a configuração padrão | Erro `OOM` na escrita (`noeviction`) | Expulsa (`stats settings`: `evictions on`) |
| Uma leitura protege a chave? | Sim, desde que em outro segundo: 100% das `hot` sobreviveram | Não. Lidas 1 vez, as 100 `hot` foram expulsas como se nunca tivessem sido lidas. Lidas 2 vezes, as 100 sobreviveram e as 300 `cold` saíram todas, nas 3 execuções |
| Alcance da expulsão | Com `allkeys-*`, todas as chaves do servidor | Só os itens de tamanho parecido: uma chave de 1 byte, a mais antiga de todas e nunca lida, sobreviveu a 305 expulsões de itens de 64 KiB |

| Exemplo | O que prova | Arquivos |
| --- | --- | --- |
| LRU em memória e no Redis | Em oito passos: LRU de capacidade 4 em memória; `noeviction`; `allkeys-lru` com 5 e com 10 amostras; `allkeys-lru` no mesmo segundo; `allkeys-random`; `volatile-lru` sem TTL; configuração do Redis restaurada | [`go/main.go`](./go/main.go) · [`python/main.py`](./python/main.py) · [`php/main.php`](./php/main.php) · [`ts/main.ts`](./ts/main.ts) |
| Sonda do Memcached (manual, fora do `tools/verify`) | Quem o Memcached expulsa quando a memória enche, com as chaves `hot` lidas 2, 1 e 0 vezes | [`python/_memcached_probe.py`](./python/_memcached_probe.py) |

```bash
tools/run src/cached_data/lru_eviction/python/main.py
tools/verify src/cached_data/lru_eviction      # as quatro linguagens, com conferência

# sonda manual: só num Memcached recém-iniciado e vazio
docker compose restart memcached
uv run src/cached_data/lru_eviction/python/_memcached_probe.py
```

Cada programa leva cerca de 12 segundos, por causa das pausas, e restaura a configuração original do Redis no fim, mesmo em erro. As chaves do exemplo não têm TTL de propósito, para a expulsão não se misturar com expiração. Fora de um experimento como este, vale a regra do assunto: sempre algum TTL (ver [`cache_aside`](../cache_aside)).

## Verificado em

Redis 7.4.12, com Go 1.27.2 (go-redis 9.24.1), Python 3.14.8 (redis 8.2.1), PHP 8.4.29 (phpredis 6.4.0) e Node.js 24.21.0 (node-redis 4.7.1), em 2026-12-30. Os 4 exemplos da pasta passam em `tools/verify src/cached_data/lru_eviction`. A sonda do Memcached rodou no Memcached 1.6.47 com pymemcache 4.0.0 e fica fora do `tools/verify`.
