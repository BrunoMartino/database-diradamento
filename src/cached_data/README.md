# Cached data

Técnicas básicas de caching: espacial, temporal, distribuído, write-through, write-back e aside.

---

## Por onde começar

| Situação | O que fazer | Tema |
| --- | --- | --- |
| Leitura repetida de dado que muda pouco | Cache-aside: ler do cache; no miss, ler do banco e popular o cache com TTL; na escrita, gravar no banco e invalidar (apagar) a chave | [`cache_aside`](./cache_aside) |
| Escrita que precisa aparecer na hora, porque a leitura precisa ver dado recente | Write-through: só confirmar a escrita depois de gravada no cache e no banco | [`write_through`](./write_through) |
| Escrita que precisa ser rápida, e perder a última escrita é tolerável | Write-back: confirmar assim que grava no cache e descarregar para o banco depois | [`write_back`](./write_back) |
| Dado que não pode sumir | A confirmação tem que esperar a fonte: write-through ou escrita direto no banco | [`write_through`](./write_through) |
| Chave quente que expira | Lock de recomputação, jitter no TTL e refresh antecipado antes de expirar | [`cache_stampede`](./cache_stampede) |
| Várias instâncias da aplicação | Cache distribuído: um serviço central (Redis, Memcached) compartilhado por todas | [`distributed_cache`](./distributed_cache) |
| Cache cheio | Política de expulsão. A clássica é o LRU: sai o item usado há mais tempo | [`lru_eviction`](./lru_eviction) |
| Dá para prever os vizinhos do dado pedido | Trazer o entorno junto no miss | [`spatial_locality`](./spatial_locality) |
| O dado muda o tempo todo e precisa ser exato, a leitura já é barata, cada leitura é única ou a query é ruim | Não usar cache | [Quando NÃO usar cache](#quando-não-usar-cache) |

## Regra de conduta

### O que fazer

- Antes de pôr um cache, decida como a cópia vai continuar coerente com a fonte quando o dado mudar. Cache troca espaço e complexidade por tempo, e o problema difícil nunca é guardar, é **manter a cópia coerente** com a fonte.
- Por padrão, use cache-aside, o padrão dominante: a aplicação lê do cache; no miss, lê do banco e popula o cache com **TTL**; na escrita, grava no banco e **invalida** (apaga) a chave, deixando o próximo leitor repopular.
- Ponha sempre algum TTL: curto para dado que muda e importa, longo para dado quase estático. Chave sem expiração é dado velho esperando acontecer.
- Para dado que não pode sumir, faça a confirmação esperar a fonte: write-through ou escrita direto no banco.
- Julgue o cache pela taxa de hit: cache bom é cache com taxa de hit alta.

### Como fazer

- Leia pelo cache. No hit, devolva na hora, sem consultar a fonte; no miss, pague a viagem à fonte e guarde o resultado para a próxima vez virar hit.
- Na escrita, invalide em vez de atualizar: evita gravar no cache um valor que talvez ninguém leia. O TTL é a rede de segurança que limita por quanto tempo um dado velho pode sobreviver a um bug de invalidação.
- Limite a janela de inconsistência com TTL curto, versionando o valor ou apagando a chave de novo após um atraso curto (double-delete). Não há eliminação perfeita sem coordenação; o que se faz é **limitar a janela** e aceitar dado velho por segundos onde o negócio tolera.
- Proteja a chave quente com lock de recomputação, jitter no TTL e refresh antecipado antes de expirar. Cacheie também o "não existe" (negative caching, com TTL curto), para buscas repetidas de chave inexistente não martelarem o banco.
- O código de cada técnica está na pasta do tema, em Go, Python, PHP e TypeScript: comece pela tabela acima.

### Quando fazer

- Escolha a técnica pela pergunta que ela responde: não há recomendação absoluta. A tabela da [Conclusão](#7-conclusão) diz quando cada uma brilha e o preço que cobra.
- Não use cache quando o dado muda o tempo todo e precisa ser exato (saldo, estoque no checkout), quando a leitura já é barata e indexada, quando cada leitura é única (sem reuso) ou para consertar query ruim.
- Não use cache no lugar de réplica de leitura nem de índice: réplica escala leitura genérica; cache elimina leitura repetida específica. Os dois se combinam, mas um não substitui o outro, e nenhum dos dois substitui índice.
- Use write-back só onde perder a última escrita é tolerável ou onde há proteção adicional (réplica do cache, log).

### Quando pedir autorização ao desenvolvedor

- Antes de pôr cache na frente de um dado: quanto dado velho o negócio tolera e o que acontece se o cache mentir são decisões do desenvolvedor. Se o dado cai em [Quando NÃO usar cache](#quando-não-usar-cache), o padrão é não usar.
- Antes de usar write-back: quem diz se perder a última escrita é tolerável é o desenvolvedor.
- Antes de mudar `maxmemory` ou a política de expulsão de um Redis em uso: a configuração vale para o servidor inteiro ([`lru_eviction`](./lru_eviction)).
- No que este assunto não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## 1. O que é caching

Caching é colocar uma **camada rápida na frente de um armazenamento lento**, guardando cópia do que provavelmente será pedido de novo, para não pagar outra vez o custo de buscar na fonte.

A ideia aparece em todas as camadas do sistema:

- A **CPU** evita ir à RAM mantendo dados quentes nos caches L1/L2/L3.
- O **banco de dados** evita ir ao disco mantendo páginas em memória (buffer pool / shared buffers).
- A **aplicação** evita ir ao banco mantendo respostas no Redis, em memória local ou num CDN na frente do servidor de origem.

Em todos os casos, a troca é a mesma: **espaço (e complexidade) por tempo**. Você gasta memória guardando cópia para economizar a viagem cara: disco, rede, query, computação.

```mermaid
flowchart LR
    C[Cliente / aplicação] -->|1. pede| Cache[(Cache<br/>rápido, pequeno)]
    Cache -->|hit: devolve na hora| C
    Cache -.->|miss: busca na fonte| DB[(Armazenamento lento<br/>banco / disco / origem)]
    DB -.->|popula o cache| Cache
```

Duas palavras que organizam tudo o que vem depois:

- **Hit:** o dado estava no cache; a fonte nem foi consultada.
- **Miss:** não estava; pagou-se a viagem à fonte, e normalmente o resultado é guardado para a próxima vez virar hit.

Cache bom é cache com taxa de hit alta. Todo o resto é, no fundo, sobre **como decidir o que guardar** num espaço finito e **como manter a cópia coerente** com a fonte quando o dado muda.

## Temas e intenções

As seções 2 a 6 do texto são os cinco primeiros temas, cada um na sua pasta. Os dois últimos vêm dos complementos práticos.

- **[Localidade espacial](./spatial_locality)** - Aproveitar a viagem cara de um miss para trazer, junto com o dado pedido, os vizinhos dele, apostando que serão pedidos em seguida;
- **[Expulsão por recência (LRU)](./lru_eviction)** - Decidir o que sai quando o cache enche: fica o que foi usado há pouco, sai o que está há mais tempo sem uso;
- **[Cache distribuído](./distributed_cache)** - Tirar o cache de dentro de cada instância da aplicação e colocá-lo num serviço compartilhado pela rede (Redis, Memcached), para que o que uma instância guarda ou invalida valha para todas;
- **[Write-through](./write_through)** - Só confirmar a escrita depois de gravada no banco e no cache, para que a leitura seguinte ache o valor novo no cache sem ir ao banco;
- **[Write-back](./write_back)** - Confirmar a escrita assim que ela entra no cache e levá-la ao banco depois, em lote, aceitando que uma escrita já confirmada pode se perder;
- **[Cache-aside](./cache_aside)** - Deixar a aplicação cuidar do cache: ler dele primeiro, buscar no banco só quando faltar e, ao escrever, gravar no banco e apagar a chave para o próximo leitor repopular;
- **[Cache stampede](./cache_stampede)** - Impedir que a expiração de uma chave quente mande todas as requisições ao banco ao mesmo tempo.

## 7. Conclusão

Sem recomendação absoluta. Cada técnica responde a uma pergunta diferente:

| Técnica | Quando brilha | Preço |
|---|---|---|
| [Espacial](./spatial_locality) | Dá para prever os vizinhos do dado pedido | Carregar dado à toa se prever mal |
| [Temporal / LRU](./lru_eviction) | Recência prevê reuso | Expulsar algo que voltaria a ser usado |
| [Distribuído](./distributed_cache) | Várias instâncias compartilhando leitura quente | Sincronização com a fonte |
| [Write-through](./write_through) | Leitura precisa ver dado recente | Latência de escrita |
| [Write-back](./write_back) | Escrita precisa ser rápida e perda é tolerável | Complexidade + risco de perder escrita confirmada |

A frase que amarra tudo: cache troca espaço e complexidade por tempo, e o problema difícil nunca é guardar, é **manter a cópia coerente** com a fonte.

## Complementos práticos

Os complementos sobre cache-aside e a janela de inconsistência estão em [`cache_aside`](./cache_aside), e o sobre stampede, em [`cache_stampede`](./cache_stampede).

### Quando NÃO usar cache

- Se o dado muda o tempo todo e precisa ser exato (saldo, estoque no checkout), cache só adiciona uma fonte de erro.
- Se a leitura já é barata e indexada, o banco com buffer pool quente já é o cache.
- Se cada leitura é única (sem reuso), taxa de hit perto de zero significa pagar a viagem ao cache **e** ao banco.
- E cache não conserta query ruim: ele esconde o sintoma até a chave expirar, e aí a query ruim volta, com stampede de brinde.

> Complemento, medido em [`distributed_cache/python/main.py`](./distributed_cache/python/main.py) e [`spatial_locality/python/main.py`](./spatial_locality/python/main.py): um `SELECT` por chave primária numa tabela de 3 linhas custou de 1,3 a 1,7 vez o `GET` da mesma informação no Redis, na mediana. Em 100 leituras de ids sorteados, guardando só o item pedido, nenhuma foi hit: cada uma foi ao cache, não achou e foi ao banco.

### Cache não é réplica de leitura

Réplica é cópia **completa e consultável** do banco, mantida pelo próprio banco via replicação; ela responde qualquer query, com lag de replicação como preço. Cache é cópia **parcial e descartável** de resultados escolhidos pela aplicação; responde só o que foi guardado, e pode ser apagado inteiro sem perda de dado. Réplica escala leitura genérica; cache elimina leitura repetida específica. Os dois se combinam, mas um não substitui o outro, e nenhum dos dois substitui [índice](../indexing).

---

## O que os exemplos provam

Complemento ao texto acima. Cada tema tem um programa por linguagem (Go, Python, PHP e TypeScript), com a mesma história e a mesma saída, que usa Redis 7 e Memcached 1.6 como cache e PostgreSQL 16 como fonte da verdade. Cada programa cria os próprios dados, confere o resultado e termina com código de saída diferente de zero se algo não bater. O que cada um mediu está no README do tema.

```bash
tools/run src/cached_data/distributed_cache/python/main.py    # um exemplo
tools/verify src/cached_data                                   # todos os temas
```
