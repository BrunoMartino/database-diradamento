# Localidade espacial — Cached data

## Intenção

*Aproveitar a viagem cara de um miss para trazer, junto com o dado pedido, os vizinhos dele, apostando que serão pedidos em seguida.*

---

## Regra de conduta

### O que fazer

- Num miss, traga junto com o dado pedido o entorno dele (páginas adjacentes, linhas próximas, o arquivo inteiro em vez de um trecho). A viagem cara à fonte é amortizada trazendo mais do que foi pedido.
- Só traga vizinhos se der para **prever** o vizinho útil. Localidade espacial é uma aposta sobre o padrão de acesso; sem padrão, é desperdício.
- Escolha a janela pelo sentido da leitura. Numa leitura que anda para a frente, o pedido e os 4 seguintes fizeram 20 idas ao banco em 100 leituras, sem linha sobrando; o pedido e 2 vizinhos de cada lado fizeram 34 idas e trouxeram 66 linhas repetidas ([`python/main.py`](./python/main.py)).
- No PostgreSQL, não conte com as linhas vizinhas de brinde só porque os ids são seguidos: a tabela guarda as linhas na ordem em que chegaram. Com os mesmos ids gravados em ordem embaralhada, 100 ids seguidos ocuparam 96 páginas em vez de 2 ([`postgresql/02_physical_order_matters.sql`](./postgresql/02_physical_order_matters.sql)).

### Como fazer

- **Na aplicação.** No miss, peça à fonte o intervalo em volta do item e guarde tudo o que veio numa viagem só ao cache, com TTL. Trecho de [`python/main.py`](./python/main.py); o mesmo está em [`go/main.go`](./go/main.go), [`php/main.php`](./php/main.php) e [`ts/main.ts`](./ts/main.ts):

  ```python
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
  ```

- **No banco (PostgreSQL).** Conte as páginas que a consulta toca com `EXPLAIN (ANALYZE, BUFFERS)` ([`postgresql/01_neighbors_share_page.sql`](./postgresql/01_neighbors_share_page.sql)) e confira se a ordem física segue a chave com `pg_stats.correlation` ([`postgresql/02_physical_order_matters.sql`](./postgresql/02_physical_order_matters.sql)).

### Quando fazer

- Quando o acesso tem padrão, como numa leitura em sequência. Em 100 leituras de ids seguidos, trazer os 2 vizinhos de cada lado baixou as idas ao banco de 100 para 34 ([`python/main.py`](./python/main.py)).
- Quando os dados são pedidos juntos: busque o perfil do usuário já trazendo permissões e preferências, porque a tela seguinte quase certamente vai pedir.
- Não faça quando o acesso não tem padrão: previsão errada gasta banda, memória e tempo carregando dado que ninguém vai usar e, pior, ocupa espaço que expulsaria dado quente de verdade. Em 100 leituras de ids sorteados, trazer os vizinhos poupou 4 idas ao banco e deixou no cache 376 chaves que ninguém leu ([`python/main.py`](./python/main.py)).

### Quando pedir autorização ao desenvolvedor

- Antes de pôr cache na frente de um dado, com ou sem vizinhos: quanto dado velho se tolera e o que acontece se o cache mentir dependem do negócio.
- Antes de rodar `CLUSTER` numa tabela em uso. Ele devolve as linhas vizinhas à mesma página, mas trava a tabela enquanto roda (no exemplo, até um `SELECT` de outra sessão fica esperando) e não vale para o que for gravado depois ([`postgresql/02_physical_order_matters.sql`](./postgresql/02_physical_order_matters.sql)).
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## 2. Cache espacial: localidade espacial

A aposta do cache espacial: **quem pediu um dado provavelmente vai pedir os vizinhos dele em seguida**. Então, ao buscar um bloco, traz-se junto o entorno: páginas adjacentes no disco, linhas próximas, o arquivo inteiro em vez de um trecho.

A analogia é montar um móvel da IKEA: em vez de descer três vezes para buscar ferramentas (uma viagem por ferramenta esquecida), você **prevê** o que vai precisar e desce uma vez só, com tudo na mão. A viagem cara (ir à fonte) é amortizada trazendo mais do que foi pedido.

```mermaid
flowchart TD
    A[Pedido: bloco 100] --> B[Busca na fonte]
    B --> C[Traz 98, 99, 100, 101, 102<br/>para o cache]
    C --> D[Pedido seguinte: bloco 101]
    D --> E[Hit — já estava no cache]
```

Onde isso aparece na prática:

- **Disco e sistema operacional:** leitura de um bloco traz a página inteira (4 KB ou mais) e o readahead antecipa os blocos seguintes de uma leitura sequencial.
- **Banco de dados:** a página do banco (8 KB no PostgreSQL, 16 KB no InnoDB) vem inteira para o buffer pool, com as linhas vizinhas de brinde. É uma das razões de linhas fisicamente próximas serem baratas de ler juntas ([`postgresql/01_neighbors_share_page.sql`](./postgresql/01_neighbors_share_page.sql); o tamanho da página do InnoDB aparece em [`mysql_indexing`](../../indexing/mysql_indexing/mysql/01_table_is_the_primary_key.sql)).

  > Complemento, medido em [`postgresql/01_neighbors_share_page.sql`](./postgresql/01_neighbors_share_page.sql): numa tabela em que cabem 58 linhas por página, 100 linhas com ids seguidos moram em 2 páginas e a consulta toca 4. As mesmas 100 linhas espalhadas (um id a cada 1000) moram em 100 páginas, e a consulta toca cerca de 300.

- **Aplicação:** buscar o perfil do usuário já trazendo permissões e preferências, porque a tela seguinte quase certamente vai pedir.

**Trade-off:** só vale se der para **prever** o vizinho útil. Previsão errada significa gastar banda, memória e tempo carregando dado que ninguém vai usar e, pior, ocupando espaço que expulsaria dado quente de verdade. Localidade espacial é uma aposta sobre o padrão de acesso; sem padrão, é desperdício.

> Complemento, medido em [`python/main.py`](./python/main.py): em 100 leituras em sequência, trazer junto os 2 vizinhos de cada lado baixou as idas ao banco de 100 para 34. Em 100 leituras de ids sorteados, baixou de 100 para 96 e deixou no cache 376 chaves que ninguém leu.

---

## O que os exemplos provam

Complemento ao texto acima. Um programa por linguagem lê itens pelo cache (Redis), com uma tabela de 10 000 linhas no PostgreSQL como fonte, e compara três formas de aproveitar o miss em dois padrões de acesso, com 100 leituras por cenário. O resultado sai em contadores, não em tempo. Dois roteiros SQL contam as páginas que o PostgreSQL toca.

| Padrão de acesso | O que o miss traz | Idas ao banco | Linhas trazidas | Hits | Chaves no cache | Nunca lidas |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Sequencial (ids 1000 a 1099) | só o pedido | 100 | 100 | 0 | 100 | 0 |
| | pedido ± 2 vizinhos | 34 | 170 | 66 | 104 | 4 |
| | pedido + 4 seguintes | 20 | 100 | 80 | 100 | 0 |
| Aleatório (100 ids sorteados entre 1 e 10 000) | só o pedido | 100 | 100 | 0 | 100 | 0 |
| | pedido ± 2 vizinhos | 96 | 480 | 4 | 476 | 376 |
| | pedido + 4 seguintes | 98 | 490 | 2 | 479 | 379 |

Os contadores são os mesmos em Go, Python, PHP e TypeScript. O que muda é como o cliente Redis de cada linguagem mostra o miss e agrupa várias escritas numa viagem só:

| | Miss no `GET` | Várias escritas numa viagem |
| --- | --- | --- |
| Go (`go-redis`) | erro `redis.Nil` | `Pipeline()` e `Exec(ctx)` |
| Python (`redis`) | `None` | `pipeline(transaction=False)` e `execute()` |
| PHP (`phpredis`) | `false` | `pipeline()` e `exec()` |
| TypeScript (`node-redis`) | `null` | `multi()` e `execAsPipeline()` |

No PostgreSQL 16, numa tabela de 100 000 linhas em que cabem 58 linhas por página, a linha `Buffers` do `EXPLAIN (ANALYZE, BUFFERS)` conta as páginas que a consulta tocou, somando índice e tabela:

| Consulta de 100 linhas | Páginas da tabela onde as linhas moram | Páginas tocadas (`Buffers`) |
| --- | ---: | ---: |
| Ids seguidos, gravados em ordem | 2 | 4 (2 do índice e 2 da tabela) |
| Ids espalhados (um a cada 1000) | 100 | cerca de 300 (303 na execução registrada) |
| Os mesmos ids seguidos, gravados em ordem embaralhada | 96 | 99 |
| Os mesmos ids seguidos, depois de um `CLUSTER` | 2 | 4 |

Com os ids gravados em ordem embaralhada, `pg_stats.correlation` cai de 1 para perto de 0. Depois do `CLUSTER`, o id 50050, apagado e regravado, foi parar na última página da tabela.

| Exemplo | O que prova | Arquivos |
| --- | --- | --- |
| Miss que traz os vizinhos | No acesso sequencial, 34 ou 20 idas ao banco em vez de 100; no aleatório, 4 idas poupadas ao custo de 376 chaves nunca lidas | [`go/main.go`](./go/main.go) · [`python/main.py`](./python/main.py) · [`php/main.php`](./php/main.php) · [`ts/main.ts`](./ts/main.ts) |
| A página do banco | 100 linhas vizinhas moram em 2 páginas e a consulta toca 4; 100 linhas espalhadas moram em 100 páginas e a consulta toca cerca de 300 | [`postgresql/01_neighbors_share_page.sql`](./postgresql/01_neighbors_share_page.sql) |
| Ordem física | Com os dados gravados fora de ordem, os mesmos vizinhos ocupam 96 páginas; `CLUSTER` resolve uma vez | [`postgresql/02_physical_order_matters.sql`](./postgresql/02_physical_order_matters.sql) |

```bash
tools/run src/cached_data/spatial_locality/python/main.py
tools/run src/cached_data/spatial_locality/postgresql/01_neighbors_share_page.sql
tools/verify src/cached_data/spatial_locality      # todos, com conferência
```

Os ids "aleatórios" vêm de um gerador com semente fixa, o mesmo nas quatro linguagens. Cada programa cria a tabela, confere os números e apaga a tabela e as chaves no fim.

## Verificado em

PostgreSQL 16.15 e Redis 7.4.12, com Go 1.27.2 (go-redis 9.24.1, pgx 5.14.1), Python 3.14.8 (redis 8.2.1, psycopg 3.3.11), PHP 8.4.29 (phpredis 6.4.0, PDO pgsql) e Node.js 24.21.0 (node-redis 4.7.1, pg 8.23.1), em 2026-12-30. O tamanho da página do InnoDB foi lido de um MySQL 8.4.13. Os 6 exemplos da pasta passam em `tools/verify src/cached_data/spatial_locality`.
