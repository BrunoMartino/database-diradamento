# Indexação no PostgreSQL: todo índice aponta para o heap — Indexing

## Intenção

*Saber para onde aponta um índice do PostgreSQL (a linha no heap, pelo TID, nunca a primary key) e o que isso custa: um salto na leitura e trabalho em todos os índices na escrita.*

---

## Regra de conduta

### O que fazer

- Trate todo índice do PostgreSQL, inclusive o da PK, como um ponteiro direto para a linha no heap (o TID): achou no índice, um salto e você está na linha.
- Conte cada índice como trabalho a mais na escrita: o `INSERT` e o `UPDATE` que muda coluna indexada escrevem em todos os índices da tabela, e piora com muitos índices e muitas linhas tocadas ([`postgresql/04_write_touches_every_index.sql`](./postgresql/04_write_touches_every_index.sql)).
- Conte com as versões antigas da linha que o PostgreSQL mantém por MVCC: elas ocupam o heap e os índices até o `VACUUM`. Atualizar as 100 mil linhas de uma tabela dobrou o heap e o índice da PK ([`postgresql/06_mvcc_keeps_old_versions.sql`](./postgresql/06_mvcc_keeps_old_versions.sql)).

### Como fazer

- **Deixar o `UPDATE` sem tocar nos índices (HOT).** São duas condições: a coluna alterada não ter índice e a versão nova caber na mesma página. Com `fillfactor = 70` na tabela, os 50.000 `UPDATE`s numa coluna sem índice foram HOT e nenhum índice cresceu; com as páginas cheias (o padrão, 100), nenhum foi HOT e os 5 índices foram escritos ([`postgresql/05_hot_update_needs_room.sql`](./postgresql/05_hot_update_needs_room.sql)).
- **Decidir quantos índices.** Meça antes de somar mais um: o mesmo `UPDATE` de 50.000 linhas gerou 260.930 registros de WAL nos índices com 5 índices e 52.186 com 1 ([`postgresql/05_hot_update_needs_room.sql`](./postgresql/05_hot_update_needs_room.sql)).
- **Resolver a consulta dentro do índice.** Peça só colunas que estão no índice, ou carregue a coluna com `INCLUDE`: 2.738 linhas custaram 287 páginas com `SELECT *`, 11 em index-only scan e 18 com o índice `(created_at) INCLUDE (name)`. A PK não vem dentro do índice secundário: `SELECT id ... WHERE email = ?` vai ao heap ([`postgresql/02_index_scan_vs_index_only.sql`](./postgresql/02_index_scan_vs_index_only.sql)).
- **Conferir o index-only scan.** No `EXPLAIN (ANALYZE, BUFFERS)`, `Heap Fetches` tem de ser 0. Depois de um `UPDATE` em 500 das 1.000 linhas lidas ele foi a 1.500; com um `VACUUM` comum ficou em 650 e só voltou a 0 com `VACUUM (INDEX_CLEANUP ON)` ([`postgresql/03_index_only_needs_vacuum.sql`](./postgresql/03_index_only_needs_vacuum.sql)).
- **Ver o que um comando escreveu.** A extensão `pageinspect` mostra o TID em cada entrada de índice ([`postgresql/01_tid_points_to_heap.sql`](./postgresql/01_tid_points_to_heap.sql)), e `pg_walinspect` mostra em quais índices o comando escreveu ([`postgresql/04_write_touches_every_index.sql`](./postgresql/04_write_touches_every_index.sql)).

### Quando fazer

- Preocupe-se com o número de índices e com o HOT em tabela que recebe muito `UPDATE`. O `DELETE` não entra nessa conta no momento do comando: ele só marca a linha no heap, e os índices são limpos no `VACUUM` ([`postgresql/04_write_touches_every_index.sql`](./postgresql/04_write_touches_every_index.sql)).
- Conte com index-only scan quando a consulta lê muitas linhas espalhadas pelo heap e o `VACUUM` está em dia. Para 1 linha ele lê as mesmas 4 páginas do index scan ([`postgresql/02_index_scan_vs_index_only.sql`](./postgresql/02_index_scan_vs_index_only.sql)).
- A largura da PK pesa só no índice dela: UUID em texto no lugar de `bigint` deixou o índice da PK 2,62 vezes maior e o índice secundário do mesmo tamanho ([`postgresql/07_wide_pk_stays_out_of_secondaries.sql`](./postgresql/07_wide_pk_stays_out_of_secondaries.sql)). No InnoDB ela pesa em todos: ver [`mysql_indexing`](../mysql_indexing).

### Quando pedir autorização ao desenvolvedor

- Antes de remover um índice existente para aliviar a escrita.
- Antes de criar um índice só para cobrir uma consulta (`INCLUDE`): pela regra do assunto, em [`../README.md`](../README.md), índice covering depende de conhecimento do negócio e se faz só com consentimento do desenvolvedor.
- Antes de mudar o `fillfactor` de uma tabela que já existe ou de rodar `VACUUM` manual fora de um banco de teste.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## PostgreSQL: todo índice aponta direto para a linha

Cada índice criado no PostgreSQL aponta diretamente para a linha na tabela (o heap), via um identificador interno da linha: o **TID** (*tuple ID*), que não é a primary key. Criou 5 índices, os 5 apontam para o heap.

```mermaid
flowchart LR
    subgraph PG["PostgreSQL"]
        I1[Índice em email] -->|TID| H[(Heap<br/>a linha de verdade)]
        I2[Índice em created_at] -->|TID| H
        I3[Índice da PK] -->|TID| H
    end
```

> Complemento, medido em [`postgresql/01_tid_points_to_heap.sql`](./postgresql/01_tid_points_to_heap.sql): o TID aparece em qualquer tabela como a coluna de sistema `ctid`, o par `(página, posição)` da linha no heap. Lidas com `pageinspect`, as entradas do índice da PK e as do índice de `email` guardam os mesmos TIDs.

Consequência na leitura: achou no índice, **um salto** e você está na linha. Se tudo que a query pede já está no índice, nem o salto acontece: é o *index-only scan* (daí a distinção index scan vs. index-only scan). O salto só é dispensado nas páginas do heap que o `VACUUM` já marcou como all-visible: depois de um `UPDATE` em 500 das 1.000 linhas lidas, o index-only scan foi ao heap 1.500 vezes ([`postgresql/03_index_only_needs_vacuum.sql`](./postgresql/03_index_only_needs_vacuum.sql)).

> Complemento, medido em [`postgresql/02_index_scan_vs_index_only.sql`](./postgresql/02_index_scan_vs_index_only.sql): numa tabela de 1 milhão de linhas, buscar 1 linha por `email` com `SELECT *` é um Index Scan de 4 páginas, 3 do índice e 1 do heap. As 2.738 linhas de um dia custam 287 páginas com `SELECT *` e 11 páginas em Index Only Scan, com `Heap Fetches: 0`.

## O custo aparece na escrita

- **PostgreSQL:** como todos os índices conhecem a linha, atualizar uma linha envolve avisar **todos os índices**, inclusive os de colunas que não mudaram. A exceção é o `UPDATE` que não muda coluna indexada e cabe na mesma página (HOT): não escreve em índice nenhum. Deletar só marca a linha no heap, e os índices são limpos depois, pelo `VACUUM` ([`postgresql/04_write_touches_every_index.sql`](./postgresql/04_write_touches_every_index.sql), [`postgresql/01_tid_points_to_heap.sql`](./postgresql/01_tid_points_to_heap.sql)). Não significa "lento", significa trabalho espalhado, e piora com muitos índices e muitas linhas tocadas. A Uber é o caso famoso: índices demais, e cada update/insert "detonava" todos eles (foi um dos motivos da migração PostgreSQL → MySQL deles). E vale lembrar que o PostgreSQL mantém versões antigas da linha por MVCC.

## E na leitura

- **PostgreSQL:** um salto índice → heap. Leitura muito direta.

```mermaid
flowchart TD
    Q[Query usando índice secundário] --> A{A query precisa de<br/>colunas fora do índice?}
    A -->|Postgres| B[1 salto: índice → heap via TID]
    A -->|MySQL| C[2 saltos: índice → PK → linha]
    A -->|Não precisa| D[Index-only / covering:<br/>resolve dentro do índice]
```

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos leem as páginas do heap e dos índices (`pageinspect`), os registros de WAL de cada comando (`pg_walinspect`) e as páginas lidas por consulta (`EXPLAIN (ANALYZE, BUFFERS)`). A coluna do InnoDB vem dos exemplos de [`mysql_indexing`](../mysql_indexing), com as mesmas tabelas de 1 milhão de linhas; o equivalente no MongoDB está em [`mongodb_indexing`](../mongodb_indexing).

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) |
| --- | --- | --- |
| Onde mora a linha | No heap, separado de todos os índices | Nas folhas do índice da PK (a tabela é esse índice) |
| O que o índice secundário guarda | O TID `(página, posição)` da linha | O valor da PK |
| 1 linha pela PK | 4 páginas: 3 do índice + 1 do heap | 1 descida de árvore, 3 páginas |
| 1 linha por índice secundário, todas as colunas | 4 páginas: 3 do índice + 1 do heap | 2 descidas (secundário e PK), 8 páginas |
| PK pedida pelo índice secundário | Index Scan: vai ao heap | `Using index`: a PK já está no secundário |
| 2.738 linhas por faixa, todas as colunas | 287 páginas | 2.741 descidas, cerca de 11 mil páginas pedidas |
| A mesma faixa, coberta pelo índice | 11 páginas | 3 descidas, 24 páginas |
| `UPDATE` em coluna sem índice | HOT (nenhum índice) se couber na página; senão, todos os índices | Só o índice da PK |
| `UPDATE` em coluna indexada | Todos os índices | O índice da PK e o da coluna |
| `DELETE` | Só o heap; os índices ficam para o `VACUUM` | Todos os índices |
| PK larga (UUID em texto no lugar de `BIGINT`) | Índice da PK 2,62 vezes maior; índice secundário do mesmo tamanho | Índice da PK 1,67 vez maior; cada secundário de 2,4 a 2,5 vezes maior |

"Páginas" não é a mesma unidade nos dois: no PostgreSQL são os blocos de 8 KB que o `EXPLAIN (ANALYZE, BUFFERS)` conta; no InnoDB são pedidos de página de 16 KB ao buffer pool. Nenhum tempo foi medido.

| Exemplo | O que prova |
| --- | --- |
| [`00_setup.sql`](./postgresql/00_setup.sql) | Carga: `pgidx_users`, 1 milhão de linhas, índices em `id`, `email` e `created_at` |
| [`01_tid_points_to_heap.sql`](./postgresql/01_tid_points_to_heap.sql) | Todo índice guarda o `ctid` da linha, inclusive o da PK |
| [`02_index_scan_vs_index_only.sql`](./postgresql/02_index_scan_vs_index_only.sql) | Index scan dá um salto até o heap; index-only scan não dá (`Heap Fetches: 0`) |
| [`03_index_only_needs_vacuum.sql`](./postgresql/03_index_only_needs_vacuum.sql) | Depois de um `UPDATE`, o index-only scan visita o heap até o `VACUUM` limpar os índices |
| [`04_write_touches_every_index.sql`](./postgresql/04_write_touches_every_index.sql) | `UPDATE` em coluna indexada e `INSERT` escrevem nos 5 índices; HOT e `DELETE`, em nenhum |
| [`05_hot_update_needs_room.sql`](./postgresql/05_hot_update_needs_room.sql) | 50.000 `UPDATE`s: HOT só com coluna sem índice e página com folga |
| [`06_mvcc_keeps_old_versions.sql`](./postgresql/06_mvcc_keeps_old_versions.sql) | A versão antiga fica no heap e nos índices enquanto alguém a enxerga |
| [`07_wide_pk_stays_out_of_secondaries.sql`](./postgresql/07_wide_pk_stays_out_of_secondaries.sql) | PK de 36 bytes no lugar de 8: o índice da PK cresce, o índice secundário não |

```bash
tools/run src/indexing/postgres_indexing/postgresql/00_setup.sql
tools/run src/indexing/postgres_indexing/postgresql/04_write_touches_every_index.sql
tools/verify src/indexing/postgres_indexing      # todos, com conferência
```

O `00_setup` carrega a tabela que o `02` lê; os outros exemplos criam as próprias tabelas. As extensões usadas (`pageinspect`, `pg_visibility`, `pg_walinspect` e `pgstattuple`) vêm com o PostgreSQL, e os exemplos foram rodados com o usuário `lab` do `docker-compose.yml`, que é superusuário.

## Verificado em

PostgreSQL 16.15, em 2026-12-30. Os 8 exemplos da pasta passam em `tools/verify src/indexing/postgres_indexing`. Os números da coluna do InnoDB foram medidos no MySQL 8.4.13 pelos exemplos de [`mysql_indexing`](../mysql_indexing).
