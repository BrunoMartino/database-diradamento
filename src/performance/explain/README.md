# Explain — Performance

## Intenção

*Ler o plano que o banco pretende usar para executar uma query, sem executá-la: qual acesso, em que ordem, com que custo estimado, quantas linhas e de que largura.*

---

## Regra de conduta

### O que fazer

- Rode `EXPLAIN` na query antes de culpar "o banco lento": ele é a ferramenta para enxergar o que o banco decidiu fazer com ela.
- Selecione só o que precisa. `SELECT *` para usar uma coluna só é desperdício: `width` é o que viaja pela rede até a aplicação.
- Use a estimativa em vez de `SELECT COUNT(*)` quando não precisar do número exato (o exemplo é contar likes estilo Instagram): o `COUNT(*)` fisicamente conta tudo e "mata a performance" em tabela gigante.
- Use `bigint` na PK de tabela que cresce: PK `int` estoura em ~2 bilhões.

### Como fazer

- **Ler o plano no PostgreSQL.** De baixo para cima, do nó mais interno para o externo, que é a ordem em que o trabalho acontece. O [roteiro de leitura](#como-ler-um-explain) diz o que olhar.
- **Ler o plano no MySQL e no MongoDB.** No MySQL o `EXPLAIN` padrão é uma tabela: olhe `type`, `key`, `rows`, `filtered` e `Extra` ([`mysql/01_explain_columns.sql`](./mysql/01_explain_columns.sql)). No MongoDB é `explain("queryPlanner")`, sem custo, sem `rows` e sem `width` ([`mongodb/01_query_planner.js`](./mongodb/01_query_planner.js)).
- **Ler a estimativa.** No PostgreSQL, `reltuples` em `pg_class` para a tabela inteira e o `rows` do `EXPLAIN` da própria query quando há filtro ([`postgresql/02_rows_estimate.sql`](./postgresql/02_rows_estimate.sql)). No MongoDB ela só existe para a coleção inteira, com `estimatedDocumentCount()` ([`mongodb/03_count_estimate.js`](./mongodb/03_count_estimate.js)).
- **Tirar a ida ao heap.** Peça só as colunas que o índice tem, ou leve as que faltam para dentro dele com `INCLUDE`: o plano passa a `Index Only Scan`, que no MySQL aparece como `Using index` e no MongoDB como `PROJECTION_COVERED` ([`postgresql/06_scan_types.sql`](./postgresql/06_scan_types.sql), [`mysql/04_select_star.sql`](./mysql/04_select_star.sql), [`mongodb/04_projection.js`](./mongodb/04_projection.js)).
- **Trocar `int` por `bigint`.** No PostgreSQL, `serial` cria a coluna e a sequence como `int`: troque as duas ([`postgresql/04_int_overflow.sql`](./postgresql/04_int_overflow.sql)). No MySQL o estouro chega como erro `1062`, chave duplicada ([`mysql/05_int_overflow.sql`](./mysql/05_int_overflow.sql)).

### Quando fazer

- Rode `EXPLAIN` em toda query lenta, antes de mudar a query ou o banco: ele mostra o plano sem executar.
- Rode de novo depois de criar um índice, para conferir se ele entrou no plano. No MySQL 8.4, o índice de `g` ficou de fora do `ORDER BY g` com todas as colunas e só entrou com `LIMIT 10` ou com `SELECT g` ([`mysql/06_order_by_index.sql`](./mysql/06_order_by_index.sql)).
- Use a estimativa só com estatísticas frescas: `ANALYZE`/`VACUUM` desatualizados geram plano errado, porque o planner decide com base nelas.
- Não use `EXPLAIN` para medir tempo: o custo é unidade do planner. Tempo e linhas reais, só com [`explain_analyze`](../explain_analyze).

### Quando pedir autorização ao desenvolvedor

- Antes de trocar uma contagem exata por estimativa: se o número pode ser aproximado, quem diz é a feature.
- Antes de trocar a chave primária de `int` para `bigint` numa tabela que já existe.
- Antes de criar um índice covering (com `INCLUDE`) por causa de um plano: a regra de [`when_to_use_indexing`](../../indexing/when_to_use_indexing) para "partial + covering" é fazer só com consentimento do desenvolvedor.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## A ideia central

`EXPLAIN` mostra **o plano que o PostgreSQL pretende usar** para executar uma query, sem executar. É o planner dizendo: "para esse SQL, eu vou acessar os dados assim, e estimo que custe tanto". Performance de query começa por ler esse plano: qual scan, em que ordem, com que custo estimado.

No exemplo, uma tabela `grades`, com mais de 200 milhões de linhas (`id`, `g` = nota, nome do aluno), índice apenas em `id` e `g`, sem índice no nome do aluno.

```sql
EXPLAIN SELECT * FROM grades;
-- Seq Scan on grades  (cost=0.00..2891234.56 rows=200000000 width=31)
```

> Complemento, medido em [`postgresql/01_plan_fields.sql`](./postgresql/01_plan_fields.sql): os exemplos desta pasta usam a mesma tabela com 10 milhões de linhas, e nela a mesma query sai `Seq Scan on grades  (cost=0.00..183334.80 rows=10000080 width=31)`.

NOTA = o custo não é tempo: é a unidade em que o planner compara planos, e a conta se refaz na mão (83.334 páginas × 1,0 + 10.000.080 linhas × 0,01 = 183.334,80, na tabela de 10 milhões de linhas de [`postgresql/01_plan_fields.sql`](./postgresql/01_plan_fields.sql)). Tempo em milissegundos só é medido usando `EXPLAIN ANALYZE` (ver [`explain_analyze`](../explain_analyze)).

| Campo                   | O que significa                                                                                                                                                                              |
| ----------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `Seq Scan`              | O tipo de acesso escolhido: aqui, varrer o heap inteiro (full table scan). Sem filtro e pedindo tudo, é o plano honesto. Pode virar `Parallel Seq Scan`, com workers dividindo a varredura. |
| `cost=0.00..2891234.56` | Dois números: **startup cost** (trabalho antes da primeira linha sair) e **custo total** estimado.                                                                                           |
| `rows=200000000`        | Estimativa de linhas que o nó devolve, baseada nas estatísticas da tabela.                                                                                                                   |
| `width=31`              | Largura média estimada da linha devolvida, em bytes.                                                                                                                                         |

Vigiamos aqui 3 números principais.

### Startup cost

- `Seq Scan` puro: startup ≈ 0. A primeira linha sai imediatamente, por isso `SELECT * FROM grades LIMIT 1` volta na hora mesmo com 200M de linhas.
- Se o plano precisa **trabalhar antes de entregar** (sort, aggregate), o startup sobe. É o sinal de que nada sai até esse trabalho terminar.
- O primeiro número é o mais revelador; o total é a estimativa do trabalho inteiro.

### `rows`: estimativa que também serve de atalho

A estimativa de linhas vem das estatísticas, não de contagem física. A dica: quando você não precisa do número exato (o exemplo é contar likes estilo Instagram), use a estimativa em vez de `SELECT COUNT(*)`, que fisicamente conta tudo e "mata a performance" em tabela gigante.

> Complemento: para contagem aproximada da tabela inteira, o caminho usual é `reltuples` em `pg_class` (é a mesma estatística). E estimativa só é boa se as estatísticas estiverem frescas: `ANALYZE`/`VACUUM` desatualizados geram plano errado, porque o planner decide com base nelas.

### `width` e o custo do `SELECT *`

Selecionando coluna por coluna, o `width` muda: `id` = 4 bytes (int), `g` = 8 (double), `name` ≈ 19 (média do texto), tudo junto = 31.

`width` é o que **viaja pela rede** até a aplicação. Quanto maior, mais pacotes TCP. `SELECT *` para usar uma coluna só é desperdício: selecione só o que precisa. (E um aparte: PK `int` estoura em ~2 bilhões; o Parler passou disso numa tabela de notificações. Tabela que cresce pede `bigint`.)

## Experimento 1 — ORDER BY com e sem índice

```sql
EXPLAIN SELECT * FROM grades ORDER BY g;     -- g tem índice
EXPLAIN SELECT * FROM grades ORDER BY name;  -- name não tem
```

- **ORDER BY `g`:** o índice já está ordenado, então o PostgreSQL usa o índice para entregar na ordem: startup sobe só um pouquinho (0.43 no exemplo). Ordenar vira quase de graça. No MySQL 8.4 o índice não entra sozinho: pedindo todas as colunas das 10 milhões de linhas, o plano é `type: ALL` com `Using filesort`, e o índice de `g` só é usado com `LIMIT 10` ou com `SELECT g` ([`mysql/06_order_by_index.sql`](./mysql/06_order_by_index.sql)).
- **ORDER BY `name`:** sem índice, ele varre a tabela inteira (parallel seq scan com 2 workers), depois **ordena tudo** e faz o merge dos resultados parciais. O startup do nó de sort explode: é o trabalho antes da primeira linha aparecer.

E a regra de leitura: plano se lê **de baixo para cima**, do nó mais interno para o externo. É a ordem em que o trabalho acontece.

```mermaid
flowchart BT
    subgraph Sem["ORDER BY name (sem índice)"]
        A[Parallel Seq Scan<br/>2 workers varrem o heap] --> B[Sort<br/>ordena 200M de linhas]
        B --> C[Gather Merge<br/>junta os resultados]
        C --> D[Linhas ordenadas]
    end
    subgraph Com["ORDER BY g (com índice)"]
        E[Index Scan no índice de g<br/>já nasce ordenado] --> F[Linhas ordenadas]
    end
```

## Como ler um EXPLAIN

```mermaid
flowchart TD
    A[Rode EXPLAIN na query] --> B[Leia o plano de baixo para cima<br/>do nó interno ao externo]
    B --> C{Qual scan em cada tabela?}
    C -->|Seq Scan com filtro| D[Provável índice faltando<br/>ou estatística velha]
    C -->|Index Scan| E[OK — dá para virar<br/>index-only com INCLUDE?]
    C -->|Index Only Scan| F[Caminho ideal]
    B --> G[Startup cost alto?<br/>Sort/aggregate antes da 1ª linha]
    B --> H[rows estimado vs. real<br/>muito longe? Rode ANALYZE]
    B --> I[width grande?<br/>SELECT * trazendo coluna à toa]
```

## Conclusão

`EXPLAIN` é justamente a ferramenta para enxergar o que o banco decidiu fazer com a sua query antes de culpar "o banco lento".

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos carregam a tabela `grades (id, g, name)` com 10 milhões de linhas nos três bancos (índice em `id` e em `g`, nenhum em `name`) e conferem cada afirmação no plano que o banco devolve.

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 |
| --- | --- | --- | --- |
| Comando | `EXPLAIN <query>` | `EXPLAIN <query>` (tabela), `FORMAT=TREE`, `FORMAT=JSON` | `cursor.explain("queryPlanner")` |
| Como se lê | Árvore de nós, de baixo para cima | Tabela, uma linha por tabela lida; no `TREE`, do nó mais indentado para fora | Árvore de estágios, do `inputStage` mais interno para fora; o plano escolhido fica em `winningPlan` e os outros em `rejectedPlans` |
| Tabela inteira, sem filtro | `Seq Scan` | `type: ALL` | `COLLSCAN` |
| Custo | `cost=startup..total` em todo nó. Com `LIMIT 1` o total cai de 183334.80 para 0.02; `count(*)` tem `cost=136417.97..136417.98` | Só no `TREE` e no `JSON`, um número só, sem startup: `cost=1e+6` | Não existe |
| Estimativa de linhas | `rows` por nó. Tabela: 10.000.080 (erro de 0,0008%) | `rows` (linhas lidas) e `filtered`. Tabela: 9.717.420 (erro de 2,8%) | Não existe: o plano é escolhido testando os candidatos |
| Contar a tabela × ler a estimativa | 211 ms × 0,9 ms (`reltuples`) | 2.382 ms × 1 ms | 1.448 ms × 3 ms (`estimatedDocumentCount()`) |
| Largura da linha | `width`: 31 com `*`, 4 só com `id` | Não aparece | Não aparece |
| Bytes entregues, linha inteira × só a chave | 28,8 MB × 6,9 MB em 1 milhão de linhas | 3,18 MB × 0,99 MB em 100 mil linhas | 5,0 MB × 1,4 MB em 100 mil documentos |
| Índice responde sozinho | `Index Only Scan` | `Extra: Using index` | `PROJECTION_COVERED`, sem `FETCH` |
| `ORDER BY g` (com índice), todas as linhas | `Index Scan` no índice de `g`, startup 0.43 | **Não usa o índice:** `type: ALL` com `Using filesort` | `IXSCAN` → `FETCH`, sem `SORT` |
| `ORDER BY name` (sem índice) | `Parallel Seq Scan` → `Sort` → `Gather Merge`; startup do `Sort` em 782527.54 | `type: ALL` com `Using filesort` | `COLLSCAN` → `SORT` |
| Chave `int` de 32 bits no limite | Erro `2200H` (sequence no máximo) ou `22003` (`integer out of range`) | Erro `1062`, chave duplicada | `_id` é `ObjectId`, sem sequência; contador `Int32` com `$inc` vira `Int64` |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| Carga | 10 milhões de linhas, as mesmas nos três bancos | [`00_setup.sql`](./postgresql/00_setup.sql) | [`00_setup.sql`](./mysql/00_setup.sql) | [`00_setup.js`](./mongodb/00_setup.js) |
| Os campos do plano | De onde sai cada número; `LIMIT 1` e startup | [`01_plan_fields.sql`](./postgresql/01_plan_fields.sql) | [`01_explain_columns.sql`](./mysql/01_explain_columns.sql), [`02_formats_tree_json.sql`](./mysql/02_formats_tree_json.sql) | [`01_query_planner.js`](./mongodb/01_query_planner.js) |
| Plano vencedor e rejeitados | Como o MongoDB escolhe entre dois índices | | | [`02_winning_and_rejected.js`](./mongodb/02_winning_and_rejected.js) |
| Estimativa no lugar do `COUNT(*)` | A estimativa responde na hora o que a contagem responde lendo tudo | [`02_rows_estimate.sql`](./postgresql/02_rows_estimate.sql) | [`03_rows_estimate.sql`](./mysql/03_rows_estimate.sql) | [`03_count_estimate.js`](./mongodb/03_count_estimate.js) |
| O custo do `SELECT *` | Largura da linha e bytes entregues ao cliente | [`03_width.sql`](./postgresql/03_width.sql) | [`04_select_star.sql`](./mysql/04_select_star.sql) | [`04_projection.js`](./mongodb/04_projection.js) |
| Chave de 32 bits no limite | O erro de cada banco e o conserto | [`04_int_overflow.sql`](./postgresql/04_int_overflow.sql) | [`05_int_overflow.sql`](./mysql/05_int_overflow.sql) | [`05_int_overflow.js`](./mongodb/05_int_overflow.js) |
| `ORDER BY` com e sem índice (Experimento 1) | Com índice a ordem vem pronta; sem índice, tudo é lido e ordenado antes da primeira linha | [`05_order_by_index.sql`](./postgresql/05_order_by_index.sql) | [`06_order_by_index.sql`](./mysql/06_order_by_index.sql) | [`06_sort_index.js`](./mongodb/06_sort_index.js) |
| Os três scans do fluxograma | `Seq Scan` com filtro, `Index Scan`, `Index Only Scan` e `INCLUDE` | [`06_scan_types.sql`](./postgresql/06_scan_types.sql) | (em `01`) | (em `01` e `04`) |

```bash
tools/run src/performance/explain/postgresql/00_setup.sql      # carga, uma vez
tools/run src/performance/explain/postgresql/05_order_by_index.sql
tools/verify src/performance/explain                           # todos, com conferência
```

O `00_setup` de cada banco carrega a tabela e não recarrega nada se ela já estiver inteira. É a mesma tabela dos temas [`explain_analyze`](../explain_analyze) e [`vacuum`](../vacuum).

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30, com 10 milhões de linhas em cada banco. Os 21 exemplos da pasta passam em `tools/verify src/performance/explain`. Tempo varia de máquina para máquina; custos, estimativas, planos e bytes são os desta carga. A saída de abertura do texto, da tabela de mais de 200 milhões de linhas, não tem exemplo executável na pasta.
