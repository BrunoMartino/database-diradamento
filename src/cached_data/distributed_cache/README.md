# Cache distribuído — Cached data

## Intenção

*Tirar o cache de dentro de cada instância da aplicação e colocá-lo num serviço compartilhado pela rede (Redis, Memcached), para que o que uma instância guarda ou invalida valha para todas.*

---

## Regra de conduta

### O que fazer

- Com **várias instâncias da aplicação**, use cache **distribuído**: um serviço central (Redis, Memcached) compartilhado por todas as instâncias, acessado pela rede. Cache local em cada uma significa cópias divergentes e miss em toda instância nova.
- Trate a **sincronização** como o problema central. A cópia no cache e o dado no banco são dois lugares dizendo a verdade, e toda escrita precisa decidir como os dois continuam concordando.
- Decida a sincronização sabendo que não há solução gratuita: ou a escrita fica mais lenta, ou a leitura pode ver dado velho, ou os dois. As duas respostas clássicas são sincronizar **na hora** ([write-through](../write_through)) ou sincronizar **depois** ([write-back](../write_back)).
- Espere a resposta do servidor de cache em toda escrita e em toda invalidação. Com o padrão do pymemcache (`noreply`), a outra instância leu o valor apagado em 353 a 423 de 1000 tentativas; com `default_noreply=False`, em 0 ([`python/_noreply_probe.py`](./python/_noreply_probe.py)).

### Como fazer

- **Leitura.** Siga o fluxo de leitura clássico, do diagrama abaixo: `GET` no cache; no hit, devolva o valor; no miss, `SELECT` no banco e `SET` no cache. Trecho de [`python/main.py`](./python/main.py); o mesmo está em [`go/main.go`](./go/main.go), [`php/main.php`](./php/main.php) e [`ts/main.ts`](./ts/main.ts):

  ```python
  def price(self, product: int) -> int:
      cached = self.cache.get(f"price:{product}")
      if cached is not None:
          self.hits += 1
          return int(cached)
      self.misses += 1  # miss: uma ida ao banco, e o resultado fica guardado
      (price,) = db.execute(f"SELECT price_cents FROM {TABLE} WHERE id = %s", (product,)).fetchone()
      self.cache.set(f"price:{product}", str(price))
      return price
  ```

- **Escrita.** Grave no banco e apague a chave no cache compartilhado, como em [`cache_aside`](../cache_aside). Quando o `DELETE` de uma instância retorna, nenhuma outra lê mais o valor apagado: 0 em 500 tentativas, no Redis e no Memcached ([`python/main.py`](./python/main.py)).
- **TTL.** Toda chave do cache compartilhado leva TTL (60 segundos nos programas), pela regra do assunto: sempre algum TTL.
- **pymemcache.** Crie o cliente com `default_noreply=False`. Os outros três clientes de Memcached e os quatro de Redis esperam a resposta sem configuração nenhuma.

### Quando fazer

- Quando há várias instâncias compartilhando leitura quente. No roteiro medido, a invalidação feita por uma instância valeu para a outra, a instância recém-iniciada teve 3 hits em 3 leituras, e foram 4 idas ao banco em vez de 8 ([`python/main.py`](./python/main.py)).
- Conte com o custo: a leitura do cache vira uma viagem de rede. A leitura local custa centésimos ou décimos de microssegundo; a remota, dezenas a centenas: de centenas a milhares de vezes mais, em todas as linguagens ([`python/main.py`](./python/main.py)).
- Não ponha cache na frente de leitura que já é barata e indexada: o banco com buffer pool quente já é o cache. O `SELECT` por chave primária numa tabela de 3 linhas custou de 1,3 a 1,7 vez o `GET` no Redis ([`python/main.py`](./python/main.py)).

### Quando pedir autorização ao desenvolvedor

- Antes de pôr cache na frente de um dado: quanto dado velho se tolera e o que acontece se o cache mentir dependem do negócio.
- Antes de escolher como a escrita sincroniza cache e banco, na hora ou depois: o preço (escrita mais lenta, leitura com dado velho, ou os dois) é decisão do desenvolvedor.
- Antes de cachear dado que muda o tempo todo e precisa ser exato (saldo, estoque no checkout): aí cache só adiciona uma fonte de erro.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## 4. Cache distribuído: Redis/Memcached

Até aqui, o cache morava junto de quem usa (CPU, processo, banco). Quando há **várias instâncias da aplicação**, cache local em cada uma significa cópias divergentes e miss em toda instância nova. A resposta é o cache **distribuído**: um serviço central (Redis, Memcached) compartilhado por todas as instâncias, acessado pela rede.

> Complemento, medido em [`python/main.py`](./python/main.py): com cache local, a instância B continuou servindo 10000 com o banco já em 12000, e a instância recém-iniciada teve 3 misses em 3 leituras. Com o Redis ou o Memcached no lugar, B leu 12000 e a instância nova teve 3 hits.

O fluxo de leitura clássico:

```mermaid
sequenceDiagram
    participant App as Aplicação
    participant Cache as Redis
    participant DB as Banco
    App->>Cache: GET chave
    alt hit
        Cache-->>App: valor
    else miss
        Cache-->>App: nada
        App->>DB: SELECT ...
        DB-->>App: valor
        App->>Cache: SET chave = valor
    end
```

O ganho é óbvio: uma instância popula, todas aproveitam; o banco é poupado de leituras repetidas. O custo é o problema central: **sincronização**. A cópia no cache e o dado no banco são dois lugares dizendo a verdade, e toda escrita precisa decidir como os dois continuam concordando. É um dos problemas mais difíceis do backend, porque não há solução gratuita: ou a escrita fica mais lenta, ou a leitura pode ver dado velho, ou os dois.

> Complemento, medido em [`python/main.py`](./python/main.py) e na sonda [`python/_noreply_probe.py`](./python/_noreply_probe.py): no mesmo roteiro de 9 leituras, o cache local custou 8 idas ao banco e o distribuído, 4. Com o padrão do pymemcache (`noreply`, que não espera a resposta da escrita), a outra instância leu o valor apagado em 353 a 423 de 1000 tentativas; com `default_noreply=False`, em 0.

Os dois próximos tópicos são exatamente as duas respostas clássicas a essa pergunta: sincronizar **na hora** ([write-through](../write_through)) ou sincronizar **depois** ([write-back](../write_back)).

---

## O que os exemplos provam

Complemento ao texto acima. Um programa por linguagem roda o mesmo roteiro com três "instâncias" da aplicação (A, B e C, a recém-iniciada) e três caches: um dicionário na memória de cada instância, o Redis e o Memcached. A fonte da verdade é uma tabela de 3 linhas no PostgreSQL. A conferência é por contagem (hits, misses, idas ao banco), idêntica nas quatro linguagens; as linhas com `~` trazem tempos, que mudam a cada execução.

| | Cache local | Redis | Memcached |
| --- | --- | --- | --- |
| B lê o produto 1 depois de A mudar o preço para 12000 | 10000: hit no valor velho | 12000: miss, foi ao banco | 12000: miss, foi ao banco |
| C, recém-iniciada, lê os produtos 1, 2 e 3 | 3 misses | 3 hits | 3 hits |
| Idas ao banco para 9 leituras | 8 (A 4, B 1, C 3) | 4 (A 3, B 1, C 0) | 4 (A 3, B 1, C 0) |
| A guarda e apaga uma chave, B lê em seguida, 500 vezes | Não se aplica | B achou a chave apagada 0 vezes | B achou a chave apagada 0 vezes |

O custo de uma leitura, por linguagem: 2000 leituras da mesma chave em cada cache, mediana de 3 rodadas dentro do programa e, na tabela, mediana de 3 execuções do programa. Medido com a máquina (7 núcleos) ociosa, com load average abaixo de 1. Tempo varia de máquina para máquina.

| Linguagem | Local | Redis | Memcached | Redis em relação ao local | `SELECT` por chave primária no PostgreSQL |
| --- | ---: | ---: | ---: | ---: | ---: |
| Go | 0,009 µs | 164,7 µs | 153,9 µs | 18 300× | 240,7 µs (1,5× o Redis) |
| Python | 0,055 µs | 195,4 µs | 150,9 µs | 3 553× | 252,8 µs (1,3× o Redis) |
| PHP | 0,040 µs | 68,3 µs | 68,4 µs | 1 708× | 110,6 µs (1,6× o Redis) |
| TypeScript | 0,226 µs | 178,3 µs | 170,8 µs | 789× | 310,0 µs (1,7× o Redis) |

A relação é o que importa, não o valor. As linguagens não são comparáveis entre si nesta tabela: o programa em PHP roda dentro de um container e fala com o Redis e o Memcached pela rede interna do Docker; os outros três rodam na máquina e passam pela porta publicada.

| Exemplo | O que prova | Arquivos |
| --- | --- | --- |
| Cache local × Redis × Memcached | Com cache local, B serve o preço velho e a instância nova tem miss em tudo. Com o cache distribuído, a invalidação de A vale para B e a instância nova começa com hit. No fim, o custo de cada leitura | [`go/main.go`](./go/main.go) · [`python/main.py`](./python/main.py) · [`php/main.php`](./php/main.php) · [`ts/main.ts`](./ts/main.ts) |
| Sonda `noreply` (manual, fora do `tools/verify`) | Com o padrão do pymemcache, B lê o valor que A acabou de apagar; com `default_noreply=False`, não. O número depende de uma corrida e muda a cada execução | [`python/_noreply_probe.py`](./python/_noreply_probe.py) |

```bash
tools/run src/cached_data/distributed_cache/go/main.go
tools/verify src/cached_data/distributed_cache      # as quatro linguagens, com conferência

uv run src/cached_data/distributed_cache/python/_noreply_probe.py    # sonda manual
```

## Verificado em

PostgreSQL 16.15, Redis 7.4.12 e Memcached 1.6.47, com Go 1.27.2 (go-redis 9.24.1, gomemcache, pgx 5.14.1), Python 3.14.8 (redis 8.2.1, pymemcache 4.0.0, psycopg 3.3.11), PHP 8.4.29 (phpredis 6.4.0, memcached 3.4.0, PDO pgsql) e Node.js 24.21.0 (node-redis 4.7.1, memjs 1.3.2, pg 8.23.1), em 2026-12-30. Os 4 exemplos da pasta passam em `tools/verify src/cached_data/distributed_cache`.
