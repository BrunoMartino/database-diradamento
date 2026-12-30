# Paginação: offset e cursor — Performance

## Intenção

*Entregar uma lista grande em páginas, escolhendo entre contar posições (offset) e continuar de onde a página anterior parou (cursor).*

---

## Regra de conduta

### O que fazer

- Pagine: peça ao banco uma página de cada vez, com o sort das linhas, um limite e um ponto de início.
- Escolha entre offset e "cursor" sabendo o trade-off de cada um: cada pulo do offset ainda lê todas as linhas que foram puladas, e o "cursor" não cria paginação real, somente prev e next.

### Como fazer

- **Offset.** `ORDER BY id LIMIT 10 OFFSET n`: a página 1 pula 0, a página 2 pula 10 (código em [Offset](#offset)). No MongoDB, `.skip(n).limit(10)` ([`mongodb/01_skip_cost.js`](./mongodb/01_skip_cost.js)).
- **Cursor.** `WHERE id > <último id visto> ORDER BY id LIMIT 10` (código em [Cursor](#cursor)). A página anterior é a mesma query ao contrário, `WHERE id < 11 ORDER BY id DESC LIMIT 10`, e a aplicação reordena ([`postgresql/02_cursor_cost.sql`](./postgresql/02_cursor_cost.sql)).
- **Cursor em coluna que repete.** Desempate pela chave primária, na ordenação e no cursor. Com três posts por minuto, o cursor só com `created_at` perdeu o post 11; com `(created_at, id)`, não ([`postgresql/04_non_unique_order.sql`](./postgresql/04_non_unique_order.sql)).
- **A forma do cursor composto.** No PostgreSQL, comparação de tupla: `(created_at, id) > (x, y)`. No MySQL, a forma expandida: `created_at > x OR (created_at = x AND id > y)`. No MongoDB, a expandida com `$or`. A outra forma devolve o mesmo resultado e volta a ler tudo o que vem antes ([`mysql/04_non_unique_order.sql`](./mysql/04_non_unique_order.sql), [`mongodb/04_non_unique_order.js`](./mongodb/04_non_unique_order.js)).

### Quando fazer

- Para listas/tabelas menores, use offset se paginação for importante.
- Para tabelas maiores, com muitas linhas e queries longas, use cursor: vai ser mais performático e mais rápido.
- Use cursor quando a lista recebe escritas no meio da paginação e nenhuma linha pode ser perdida ou repetida. Com offset, um `DELETE` entre as páginas fez a página 2 começar no 12 e o 11 nunca foi lido, e um `INSERT` fez o 999.991 se repetir; com cursor, nada se perdeu nem se repetiu ([`postgresql/03_changes_during_paging.sql`](./postgresql/03_changes_during_paging.sql)).

### Quando pedir autorização ao desenvolvedor

- Quando a feature não diz se a lista precisa de paginação real (ir para a página N) ou só de anterior e próximo.
- Antes de trocar offset por cursor numa listagem que já existe: o cursor tira o "ir para a página N".
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## Sobre paginação

Paginação pede para o banco por uma página de cada vez.

Cada query de página faz o sort das linhas, estabelece um limite e um ponto de início.

### Offset

O primeiro é com offset, que define quantas linhas são puladas dentro do limite de cada página, assim:

```sql
SELECT * FROM posts
ORDER BY id
LIMIT 10
OFFSET 0;
```

- Página 1 não pula, ou pula 0 post;
- página 2 pula 10;
- página 3 pula 20;
- página 4 pula 30.

O trade-off de usar offset nasce da performance, onde cada pulo ainda lê todas as linhas da tabela que foram puladas, e em queries enormes, a partir de 900 mil linhas, pode levar até meio segundo de leitura.

> Complemento, medido em [`postgresql/01_offset_cost.sql`](./postgresql/01_offset_cost.sql) e nos exemplos `01` de MySQL e MongoDB: numa `posts` de 1 milhão de linhas, a página com `OFFSET 900000` leu 900.010 linhas no PostgreSQL para devolver 10, e levou 125,1 ms no PostgreSQL, 437,3 ms no MySQL e 251,4 ms no MongoDB.

Além disso, um `DELETE` que ocorra durante a paginação cria uma linha fantasma que fica de fora do offset, que nunca vai ser lida por ele a menos que reinicie.

### Cursor

Assim, uma solução e outra forma de iniciar a paginação seria com:

```sql
SELECT * FROM posts
WHERE id > 10
ORDER BY id
LIMIT 10;
```

Aqui o `id` é o "cursor" e a próxima página começa sempre imediatamente no id seguinte ao do limite. Além disso, ele não tem custo de leitura de linhas puladas, e mesmo em tabelas enormes o custo de leitura por "cursor" fica abaixo de 2 milissegundos: numa `posts` de 1 milhão de linhas, 10 linhas lidas em qualquer profundidade e 0,02 ms no PostgreSQL, de 0,09 a 0,11 ms no MySQL e de 0,9 a 1,5 ms no MongoDB, este medido no cliente ([`postgresql/02_cursor_cost.sql`](./postgresql/02_cursor_cost.sql), [`mysql/02_cursor_cost.sql`](./mysql/02_cursor_cost.sql), [`mongodb/02_cursor_cost.js`](./mongodb/02_cursor_cost.js)).

O principal trade-off é que "cursor" não cria paginação real, somente prev e next dentro dele.

### Quando usar cada um

Assim, para listas/tabelas menores, offset é uma boa solução se paginação for importante, enquanto que para tabelas maiores, com muitas linhas e queries longas, cursor vai ser mais performático e mais rápido.

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos paginam uma tabela `posts` de 1 milhão de linhas nos três bancos, com página de 10, e medem linhas lidas e tempo (mediana de 3 execuções) por offset e por cursor.

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 |
| --- | --- | --- | --- |
| Offset | `LIMIT 10 OFFSET n` | `LIMIT 10 OFFSET n` | `.skip(n).limit(10)` |
| O que o offset de 900.000 lê | 900.010 linhas (`Index Scan ... rows=900010`), 24.416 páginas | 900.011 leituras de índice (`Handler_read_*`) | 900.010 chaves de índice e só 10 documentos: o estágio `SKIP` fica antes do `FETCH` |
| Tempo do offset em 0, 100.000 e 900.000 | 0,04 ms, 15,1 ms e 125,1 ms | 0,06 ms, 16,0 ms e 437,3 ms | 1,1 ms, 27,9 ms e 251,4 ms |
| Cursor | `WHERE id > x ORDER BY id LIMIT 10` | Igual | `find({ _id: { $gt: x } }).sort({ _id: 1 }).limit(10)` |
| O que o cursor lê, em qualquer profundidade | 10 linhas, de 4 a 6 páginas | 10 leituras de índice | 10 chaves, 10 documentos |
| Tempo do cursor depois de 900.000 | 0,02 ms | 0,11 ms | 1,0 ms (medido no cliente) |
| `DELETE` entre as páginas, com offset | Página 2 começa no 12: o 11 se perde | Igual | Igual |
| `INSERT` entre as páginas, com offset (mais novo primeiro) | Página 2 repete o 999.991 | Igual | Igual |
| As mesmas escritas, com cursor | Nada se perde, nada se repete | Igual | Igual |
| Cursor composto `(created_at, id)`, forma que usa o índice | Comparação de tupla: `(created_at, id) > (x, y)` vira `Index Cond`, 10 linhas lidas | Forma expandida: `created_at > x OR (created_at = x AND id > y)` vira faixa do índice, 11 leituras | Forma expandida com `$or`: 10 chaves lidas |
| A outra forma, mesmo resultado | Expandida com `OR` vira `Filter`: 900.000 linhas lidas e descartadas, 194 ms contra 0,07 ms | Tupla: o índice é percorrido do início, 900.011 leituras, 1.651 ms contra 0,35 ms | `$expr` comparando arrays: 900.010 chaves lidas |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| Carga | 1 milhão de posts, os mesmos nos três bancos | [`00_setup.sql`](./postgresql/00_setup.sql) | [`00_setup.sql`](./mysql/00_setup.sql) | [`00_setup.js`](./mongodb/00_setup.js) |
| Offset | Lê tudo o que pula: o custo cresce com a profundidade | [`01_offset_cost.sql`](./postgresql/01_offset_cost.sql) | [`01_offset_cost.sql`](./mysql/01_offset_cost.sql) | [`01_skip_cost.js`](./mongodb/01_skip_cost.js) |
| Cursor | Lê só a página, em qualquer profundidade; próxima e anterior | [`02_cursor_cost.sql`](./postgresql/02_cursor_cost.sql) | [`02_cursor_cost.sql`](./mysql/02_cursor_cost.sql) | [`02_cursor_cost.js`](./mongodb/02_cursor_cost.js) |
| Escritas no meio da paginação | `DELETE` faz o offset perder uma linha, `INSERT` faz repetir; o cursor não sofre | [`03_changes_during_paging.sql`](./postgresql/03_changes_during_paging.sql) | [`03_changes_during_paging.sql`](./mysql/03_changes_during_paging.sql) | [`03_changes_during_paging.js`](./mongodb/03_changes_during_paging.js) |
| Ordenação por coluna que repete | Cursor precisa de desempate; a forma de escrever muda por banco | [`04_non_unique_order.sql`](./postgresql/04_non_unique_order.sql) | [`04_non_unique_order.sql`](./mysql/04_non_unique_order.sql) | [`04_non_unique_order.js`](./mongodb/04_non_unique_order.js) |

```bash
tools/run src/performance/pagination/postgresql/00_setup.sql
tools/run src/performance/pagination/postgresql/03_changes_during_paging.sql
tools/verify src/performance/pagination      # todos, com conferência
```

O `00_setup` carrega a tabela `posts (id, author_id, title, body, created_at)`, com chave primária em `id` e índice em `(created_at, id)`, e não recarrega nada se ela já estiver inteira. No PostgreSQL as linhas lidas e as páginas tocadas saem de `EXPLAIN (ANALYZE, BUFFERS)`; no MySQL, dos contadores de sessão `Handler_read_*`; no MongoDB, de `explain("executionStats")`.

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30, com 1 milhão de linhas em `posts`. Os 15 exemplos da pasta passam em `tools/verify src/performance/pagination`. Linhas lidas, páginas e planos são os desta carga; tempos são mediana de 3 execuções e variam de máquina para máquina.
