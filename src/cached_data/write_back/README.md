# Write-back — Cached data

## Intenção

*Confirmar a escrita assim que ela entra no cache e levá-la ao banco depois, em lote, aceitando que uma escrita já confirmada pode se perder.*

---

## Regra de conduta

### O que fazer

- Use write-back só onde perder a última escrita é tolerável ou onde há proteção adicional (réplica do cache, log). Para dado que não pode sumir, a confirmação tem que esperar a fonte: [write-through](../write_through) ou escrita direto no banco.
- Confirme a escrita assim que ela gravar no cache, marque a chave como dirty e descarregue para o banco depois, em lote ou periodicamente (o flush).
- Siga a regra "sempre algum TTL, porque chave sem expiração é dado velho esperando acontecer" com uma ressalva: a chave que ainda não foi para o banco fica sem TTL e só ganha TTL quando o flush a grava. Com TTL de 200 ms ela expirou antes do flush e levou a escrita confirmada ([`python/main.py`](./python/main.py), seções 2 e 6).
- Valide na aplicação, antes de confirmar, o que o banco recusaria. O cliente gravou `views = -5` e recebeu ok; o `CHECK (views >= 0)` só falhou no flush, que desfez o lote inteiro (seção 5).

### Como fazer

Grave o valor e a marca de dirty juntos, num `MULTI`. Função `write` de [`python/main.py`](./python/main.py); o mesmo está em [`go/main.go`](./go/main.go), [`php/main.php`](./php/main.php) e [`ts/main.ts`](./ts/main.ts):

```python
def write(article_id: int, views: int) -> None:
    """Confirma só com o cache: grava o valor (sem TTL) e marca a chave como dirty."""
    pipe = rd.pipeline(transaction=True)
    pipe.set(key(article_id), views)
    pipe.sadd(DIRTY, article_id)
    pipe.execute()
```

- **Rastrear dirty.** No flush, tire o lote do conjunto dirty antes de ler os valores, numa operação atômica (`SUNIONSTORE` + `DEL` dentro de `MULTI`, função `take_dirty`). O flush que lê o conjunto, grava no banco e só então apaga o conjunto perdeu a marca da escrita que chegou no meio: cache em 301, banco em 300 e nada marcado (seção 4).
- **Tratar falha de flush.** Grave o lote numa transação e só o esqueça depois do `COMMIT`. Quando o banco recusou o lote, as chaves continuaram nele e entraram na tentativa seguinte (seção 5).
- **Ordenar escritas.** Conte que o flush grava o valor que está na chave quando o lote é lido, não a sequência de escritas. De 100 escritas na mesma chave, só o último valor (201) chegou ao banco (seção 3).
- **Lista de dirty no Redis, não no Memcached.** No Memcached não há conjunto nem transação: `get` e `delete` da lista são dois comandos, e a marca que chegou entre eles se perdeu (seção 7).
- **Memória do Redis.** Confira a `maxmemory-policy` do Redis que guarda chaves dirty. Com `maxmemory` atingido, `allkeys-lru` expulsou a chave dirty; `volatile-lru` manteve a chave, que não tem TTL, e recusou a escrita nova com erro `OOM` ([`_real_crash.sh`](./_real_crash.sh), seção 4).

### Quando fazer

- Use quando a escrita precisa ser rápida e a perda é tolerável. No teste, 100 escritas levaram de 15 a 46 ms no cache, mais 3 a 22 ms do flush, contra 156 a 425 ms direto no banco (seção 3).
- Use quando a mesma chave é escrita muitas vezes entre um flush e outro: escritas repetidas na mesma chave colapsam num flush só. As 100 escritas viraram 1 UPDATE (seção 3).
- Não use para dado que não pode sumir.
- Não use quando outro sistema lê a tabela direto e precisa do valor atual. Até o flush, quem lê pelo cache viu 101 e quem consultou o banco viu 100 (seção 1).

### Quando pedir autorização ao desenvolvedor

- Antes de usar write-back num dado: se perder a última escrita é tolerável, quem decide é o negócio. Para dado que não pode sumir, a confirmação tem que esperar a fonte.
- Antes de mudar a persistência (`appendonly`, `appendfsync`) ou a `maxmemory-policy` do Redis para proteger as chaves dirty. Com `appendfsync always` a escrita sobreviveu ao SIGKILL, e um cliente fez de 54 a 307 `SET` por segundo, contra 14 a 56 mil sem log ([`_real_crash.sh`](./_real_crash.sh)).
- Antes de definir de quanto em quanto tempo o flush roda: é por quanto tempo o banco fica com o valor antigo.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## 6. Write-back: escrita assíncrona, flush depois

No write-back (write-behind), a escrita é confirmada assim que grava **no cache**. As páginas alteradas são marcadas como **dirty** (sujas) e descarregadas para o banco depois, em lote ou periodicamente: o **flush**.

```mermaid
sequenceDiagram
    participant App as Aplicação
    participant Cache as Cache
    participant DB as Banco
    App->>Cache: escreve valor novo
    Cache-->>App: ok — responde já
    Note over Cache: página marcada dirty
    Cache->>DB: flush assíncrono (depois)
```

**Vantagem:** escrita rapidíssima. Responde na velocidade do cache, e escritas repetidas na mesma chave colapsam num flush só.

**Custos, e são sérios:**

- **Complexidade muito maior:** rastrear dirty, agendar flush, tratar falha de flush, ordenar escritas.
- **Risco de perda:** se o cache morrer antes do flush, a escrita confirmada ao cliente **some**. No Redis 7 com a configuração padrão, depois de um SIGKILL ele voltou sem o valor e sem a marca de dirty; na parada limpa (SIGTERM) gravou um snapshot antes de sair e a escrita sobreviveu; com log em disco (`appendfsync always`), sobreviveu também ao SIGKILL ([`_real_crash.sh`](./_real_crash.sh)). A escrita some também sem o cache morrer, se a chave que ainda não foi para o banco tiver TTL: com 200 ms ela expirou antes do flush ([`python/main.py`](./python/main.py), seção 6). Isso quebra a durabilidade, o D do ACID: o sistema disse "gravado" e não estava. É a mesma razão de discos e sistemas operacionais tratarem write-back com tanto cuidado (barreiras, `fsync`).

Write-back faz sentido onde perder a última escrita é tolerável ou onde há proteção adicional (réplica do cache, log). Para dado que não pode sumir, a confirmação tem que esperar a fonte: write-through ou escrita direto no banco.

> Complemento, medido em [`_real_crash.sh`](./_real_crash.sh): com o log em disco (`appendfsync always`), um cliente fez de 54 a 307 `SET` por segundo; sem log, de 14 a 56 mil. Réplica do cache não foi testada.

---

## O que os exemplos provam

Complemento ao texto acima. Um programa por linguagem, com a mesma história e a mesma saída: a escrita entra no Redis, o id da linha entra num conjunto dirty e um flush leva o lote ao PostgreSQL, onde os UPDATEs são contados. Os programas simulam a morte do cache apagando as chaves `write_back:*`; o roteiro [`_real_crash.sh`](./_real_crash.sh) mata um Redis de verdade, em containers próprios e descartáveis. Os resultados são iguais nas quatro linguagens; muda o cliente de Memcached da seção 7:

| | Go | Python | PHP | TypeScript |
| --- | --- | --- | --- | --- |
| Exemplo | [`go/main.go`](./go/main.go) | [`python/main.py`](./python/main.py) | [`php/main.php`](./php/main.php) | [`ts/main.ts`](./ts/main.ts) |
| Cliente de Memcached | gomemcache | pymemcache 4.0.0 | ext-memcached 3.4.0. Vem com `Memcached::OPT_COMPRESSION` ligada, e com ela `append` não grava: devolve `NULL` com o aviso "cannot append/prepend with compression turned on". O exemplo desliga a opção | memjs 1.3.2. Não expõe `cas` |

Não foi testado: réplica do cache, `appendfsync everysec`, queda da máquina inteira (o SIGKILL mata o processo, mas o sistema operacional continua de pé) e dois flushes simultâneos.

| Exemplo | O que prova |
| --- | --- |
| Seção 1. Escrita confirmada só com o cache | Depois de `write(1, 101)`, o cache tem 101, o banco continua com 100 e a linha não recebeu nenhum UPDATE. A chave dirty não tem TTL |
| Seção 2. Flush | As chaves dirty vão para o banco numa transação; o conjunto esvazia e as chaves ganham TTL |
| Seção 3. Escritas repetidas | 100 escritas na mesma chave = 1 UPDATE, com o último valor (201); direto no banco = 100 UPDATEs. Tempo: 15 a 46 ms no cache (mediana 25 ms), mais 3 a 22 ms do flush (mediana 4 ms), contra 156 a 425 ms direto no banco (mediana 240 ms) |
| Seção 4. Escrita no meio do flush | O flush que lê o conjunto dirty, grava no banco e só então apaga o conjunto perde a marca da escrita que chega no meio: cache em 301, banco em 300 e nada marcado. Tirando o lote do conjunto antes de ler, numa operação atômica, essa escrita vai no flush seguinte |
| Seção 5. Falha de flush | O cliente grava `views = -5` e recebe ok; o `CHECK (views >= 0)` só falha no flush. O lote é uma transação: o valor válido de outra chave também não chega ao banco, e as duas chaves ficam para a tentativa seguinte |
| Seção 6. A perda | Sem as chaves do cache, a escrita confirmada some. Uma chave dirty com TTL de 200 ms expira antes do flush, e o valor confirmado some também |
| Seção 7. Memcached | Ler e apagar a lista de dirty são dois comandos, e a marca que chega entre eles se perde |
| [`_real_crash.sh`](./_real_crash.sh), fora de `tools/verify` | A morte de verdade do Redis, na saída abaixo. Na seção 4, com `maxmemory` atingido e sem ninguém morrer: com `volatile-lru` a chave dirty fica, porque não tem TTL, mas a escrita nova é recusada com erro `OOM`; com `allkeys-lru` a chave dirty é expulsa para dar lugar a chaves novas |

Os tempos da seção 3 são de 12 execuções (3 por linguagem) numa máquina de 7 núcleos dividida com outros processos (load average entre 4 e 8); os do log, de 11 execuções. Tempo varia de máquina para máquina; a contagem de UPDATEs, não.

```bash
tools/run src/cached_data/write_back/ts/main.ts
tools/verify src/cached_data/write_back        # as quatro linguagens
src/cached_data/write_back/_real_crash.sh      # a morte de verdade, em containers próprios
```

Saída real de `_real_crash.sh`, seções 1 a 3 de 4:

```text
Write-back · a morte de verdade do cache (Redis server v=7.4.12)

== 1. Configuração padrão, processo morto com SIGKILL ==
    save = 3600 1 300 100 60 10000; appendonly = no
    ✔ escrita confirmada: valor 500 no cache e 1 chave dirty
    ✔ depois do SIGKILL o Redis volta vazio: nem o valor nem a marca de dirty

== 2. Configuração padrão, parada limpa (SIGTERM) ==
    ✔ na parada limpa o Redis grava um snapshot antes de sair: a escrita sobrevive

== 3. Log de escrita (appendonly yes, appendfsync always), SIGKILL ==
    ✔ com o log em disco a cada comando, a escrita sobrevive ao SIGKILL
    ~ SETs por segundo, 1 cliente: 44776 sem log; 241 com fsync a cada comando
```

## Verificado em

Redis 7.4.12, Memcached 1.6.47 e PostgreSQL 16.15, com Go 1.27.2 (go-redis 9.24.1, gomemcache, pgx 5.14.1), Python 3.14.8 (redis-py 8.2.1, pymemcache 4.0.0, psycopg 3.3.11), PHP 8.4.29 (phpredis 6.4.0, ext-memcached 3.4.0) e Node.js 24.21.0 (node-redis 4.7.1, memjs 1.3.2, pg 8.23.1), em 2026-12-30. Os 4 exemplos da pasta passam em `tools/verify src/cached_data/write_back`; `_real_crash.sh` foi executado 6 vezes na forma atual, todas com as 6 conferências passando.
