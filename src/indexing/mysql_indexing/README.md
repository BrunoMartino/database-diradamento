# Indexação no MySQL (InnoDB): o índice secundário aponta para a PK — Indexing

## Intenção

*Saber que no InnoDB a tabela é o índice da primary key e que todo índice secundário guarda o valor da PK no lugar de um ponteiro para a linha, e o que isso custa: um salto a mais na leitura e uma PK cuja escolha é crítica para performance.*

---

## Regra de conduta

### O que fazer

- Não atualize PK no InnoDB: se você atualizar o valor da PK, todos os índices secundários precisam ser atualizados, porque todos guardam esse valor.
- Escolha a PK com cuidado: no InnoDB ela é crítica para performance, porque a tabela é o índice da PK e todo índice secundário guarda o valor dela.
- Prefira PK estreita: ela é copiada para todos os índices secundários. Com as mesmas 500 mil linhas, trocar `BIGINT` por `CHAR(36)` (UUID em texto) levou os índices de 55,1 MB para 118,4 MB, com cada secundário mais de 2 vezes maior ([`mysql/03_wide_pk_bloats_secondaries.sql`](./mysql/03_wide_pk_bloats_secondaries.sql)).
- Defina sempre a PK: sem ela o InnoDB organiza a tabela por um índice `UNIQUE` de colunas `NOT NULL` ou por uma chave escondida que nenhum `SELECT` enxerga ([`mysql/04_hidden_primary_key.sql`](./mysql/04_hidden_primary_key.sql)).

### Como fazer

- **Aproveitar a PK que vem "de brinde".** Consulta que só precisa da PK e da coluna indexada resolve dentro do índice secundário, sem índice novo: confira `Using index` no `EXPLAIN` ([`mysql/02_secondary_index_carries_pk.sql`](./mysql/02_secondary_index_carries_pk.sql)).
- **Evitar o segundo salto.** Leia pela PK (1 descida de árvore, 3 páginas, a linha inteira já está na folha) ou peça só a coluna indexada e a PK. Numa faixa de 2.738 linhas, a consulta coberta fez 3 descidas e a que pedia outra coluna, 2.741 ([`mysql/02_secondary_index_carries_pk.sql`](./mysql/02_secondary_index_carries_pk.sql)).
- **Ver o que cada índice guarda.** `mysql.innodb_index_stats` descreve a chave do índice criado em `(email)` como `email,id` ([`mysql/02_secondary_index_carries_pk.sql`](./mysql/02_secondary_index_carries_pk.sql)). `information_schema.INNODB_INDEXES` mostra o índice clustered e, na tabela sem PK, o `GEN_CLUST_INDEX` ([`mysql/01_table_is_the_primary_key.sql`](./mysql/01_table_is_the_primary_key.sql), [`mysql/04_hidden_primary_key.sql`](./mysql/04_hidden_primary_key.sql)).
- **Ver o que uma escrita tocou.** `information_schema.INNODB_BUFFER_PAGE` mostra em quais índices ficaram páginas modificadas depois de cada comando ([`mysql/05_update_cost_by_column.sql`](./mysql/05_update_cost_by_column.sql)).

### Quando fazer

- Decida a PK ao criar a tabela: ela está dentro de todo índice secundário e é o segundo salto de toda leitura que não é coberta.
- Preocupe-se com o segundo salto em consulta que lê muitas linhas por índice secundário e pede colunas de fora dele. Pela PK, ou com a consulta coberta, ele não existe.
- Conte com `UPDATE` barato quando a coluna não tem índice (só o `PRIMARY` é modificado) e com `DELETE` caro em tabela de muitos índices: apagar 1 linha modificou páginas dos 5 índices ([`mysql/05_update_cost_by_column.sql`](./mysql/05_update_cost_by_column.sql)).
- Tudo isso vale para o InnoDB, que é o padrão. No MyISAM a PK é um índice à parte e o índice secundário não a carrega: ele tem o mesmo tamanho com PK `BIGINT` e com PK `CHAR(36)` ([`mysql/06_myisam_points_to_row.sql`](./mysql/06_myisam_points_to_row.sql)).

### Quando pedir autorização ao desenvolvedor

- Se uma feature parecer exigir a troca do valor de uma PK: a regra é não atualizar, então pare e pergunte.
- Antes de trocar a PK de uma tabela que já existe (as colunas, o tipo ou a forma de gerar).
- Antes de trocar a engine de uma tabela, ou de ligar no servidor `sql_require_primary_key` ou `sql_generate_invisible_primary_key`, que vêm desligadas ([`mysql/04_hidden_primary_key.sql`](./mysql/04_hidden_primary_key.sql)).
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## MySQL/InnoDB: índice secundário aponta para a PK

No InnoDB, a tabela **é** o índice da primary key (clustered): as folhas dele são as próprias linhas. Todo índice secundário, em vez de apontar para a linha, guarda o **valor da PK**, e chegar na linha exige um salto extra pela árvore da PK.

```mermaid
flowchart LR
    subgraph MY["MySQL / InnoDB"]
        S1[Índice secundário<br/>em email] -->|valor da PK| PK[Índice clustered da PK]
        S2[Índice secundário<br/>em created_at] -->|valor da PK| PK
        PK --> R[(Folhas = as linhas)]
    end
```

> Complemento, medido em [`mysql/01_table_is_the_primary_key.sql`](./mysql/01_table_is_the_primary_key.sql) e [`mysql/02_secondary_index_carries_pk.sql`](./mysql/02_secondary_index_carries_pk.sql): o `DATA_LENGTH` da tabela de 1 milhão de linhas, 78.233.600 bytes, é exatamente o tamanho do índice `PRIMARY`. O índice criado só em `(email)` aparece em `mysql.innodb_index_stats` com a chave `email,id`.

Detalhes que vale ressaltar: o MySQL permite trocar a engine da tabela (MyISAM, por exemplo, aponta direto para a linha, como o PostgreSQL); o InnoDB é o padrão. E se você não define PK, o InnoDB usa como clustered um índice `UNIQUE` de colunas `NOT NULL`, se houver; senão, cria uma escondida (o índice `GEN_CLUST_INDEX`, sobre a coluna interna `DB_ROW_ID`), que nenhum `SELECT` enxerga ([`mysql/04_hidden_primary_key.sql`](./mysql/04_hidden_primary_key.sql)).

> Complemento, medido em [`mysql/06_myisam_points_to_row.sql`](./mysql/06_myisam_points_to_row.sql): no MyISAM do MySQL 8.4, o índice secundário tem o mesmo tamanho com PK `BIGINT` e com PK `CHAR(36)`, e não devolve a PK sem ir até a linha.

## O custo aparece na escrita

- **MySQL:** atualizar mexe na PK; os secundários continuam apontando para o mesmo valor de PK e nem ficam sabendo, **exceto** o índice da coluna que você alterou, que precisa ser atualizado. Deletar mexe em todos os índices: a linha tem uma entrada em cada um ([`mysql/05_update_cost_by_column.sql`](./mysql/05_update_cost_by_column.sql)).
- **Armadilha do MySQL:** se você atualizar o **valor da PK**, aí sim todos os índices secundários precisam ser atualizados, porque todos guardam esse valor. Não atualize PK no InnoDB.

> Complemento, medido em [`mysql/05_update_cost_by_column.sql`](./mysql/05_update_cost_by_column.sql): numa tabela com a PK e 4 índices secundários, o `UPDATE` de 1.000 linhas numa coluna sem índice modificou 5 páginas, todas do `PRIMARY`. O mesmo `UPDATE` na PK modificou cerca de 80, espalhadas pelos 5 índices.

## E na leitura

- **MySQL:** índice secundário → PK → linha. Um salto a mais, geralmente imperceptível, mas existe, e se repete a cada linha lida: 2 descidas de árvore em vez de 1 para buscar 1 linha, e 2.741 em vez de 3 numa faixa de 2.738 linhas ([`mysql/02_secondary_index_carries_pk.sql`](./mysql/02_secondary_index_carries_pk.sql)). Em compensação, como a PK vem "de brinde" dentro de todo índice secundário, query que só precisa da PK + coluna indexada resolve **dentro do índice secundário**, e por isso a escolha da PK no InnoDB é crítica para performance.

```mermaid
flowchart TD
    Q[Query usando índice secundário] --> A{A query precisa de<br/>colunas fora do índice?}
    A -->|Postgres| B[1 salto: índice → heap via TID]
    A -->|MySQL| C[2 saltos: índice → PK → linha]
    A -->|Não precisa| D[Index-only / covering:<br/>resolve dentro do índice]
```

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos leem `information_schema.INNODB_*` e `mysql.innodb_index_stats` e contam, antes e depois de cada consulta, as descidas de árvore e as páginas pedidas ao buffer pool. A coluna do PostgreSQL vem dos exemplos de [`postgres_indexing`](../postgres_indexing), com as mesmas tabelas de 1 milhão de linhas; o equivalente no MongoDB está em [`mongodb_indexing`](../mongodb_indexing).

| | MySQL 8.4 (InnoDB) | PostgreSQL 16 |
| --- | --- | --- |
| Onde mora a linha | Nas folhas do índice da PK (a tabela é esse índice) | No heap, separado de todos os índices |
| O que o índice secundário guarda | O valor da PK | O TID `(página, posição)` da linha |
| Tabela sem PK | Ganha um índice clustered escondido (`GEN_CLUST_INDEX`), e os secundários guardam a chave dele | Não se aplica: os índices guardam o TID, não a PK |
| 1 linha pela PK | 1 descida de árvore, 3 páginas | 4 páginas: 3 do índice + 1 do heap |
| 1 linha por índice secundário, todas as colunas | 2 descidas (secundário e PK), 8 páginas | 4 páginas: 3 do índice + 1 do heap |
| PK pedida pelo índice secundário | `Using index`: a PK já está no secundário | Index Scan: vai ao heap |
| 2.738 linhas por faixa, todas as colunas | 2.741 descidas, cerca de 11 mil páginas pedidas | 287 páginas |
| A mesma faixa, coberta pelo índice | 3 descidas, 24 páginas | 11 páginas |
| `UPDATE` em coluna sem índice | Só o índice da PK | HOT (nenhum índice) se couber na página; senão, todos os índices |
| `UPDATE` em coluna indexada | O índice da PK e o da coluna | Todos os índices |
| `UPDATE` da PK | Todos os índices | Todos os índices |
| `DELETE` | Todos os índices | Só o heap; os índices ficam para o `VACUUM` |
| PK larga (UUID em texto no lugar de `BIGINT`) | Índice da PK 1,67 vez maior; cada secundário de 2,4 a 2,5 vezes maior | Índice da PK 2,62 vezes maior; índice secundário do mesmo tamanho |

"Páginas" não é a mesma unidade nos dois: no InnoDB são pedidos de página de 16 KB ao buffer pool; no PostgreSQL são os blocos de 8 KB que o `EXPLAIN (ANALYZE, BUFFERS)` conta. Nenhum tempo foi medido: o que se mede do salto a mais são descidas e páginas.

| Exemplo | O que prova |
| --- | --- |
| [`00_setup.sql`](./mysql/00_setup.sql) | Carga: `myidx_users` (1 milhão de linhas) e duas tabelas de 500 mil linhas, com PK `BIGINT` e com PK `CHAR(36)` |
| [`01_table_is_the_primary_key.sql`](./mysql/01_table_is_the_primary_key.sql) | A tabela é o índice clustered da PK: `DATA_LENGTH` é o tamanho do `PRIMARY`, e `ORDER BY id` não ordena |
| [`02_secondary_index_carries_pk.sql`](./mysql/02_secondary_index_carries_pk.sql) | O secundário guarda `email,id`; PK + coluna indexada dá `Using index`; outra coluna custa uma descida a mais, por linha |
| [`03_wide_pk_bloats_secondaries.sql`](./mysql/03_wide_pk_bloats_secondaries.sql) | PK `CHAR(36)` no lugar de `BIGINT`: cada índice secundário fica mais de 2 vezes maior |
| [`04_hidden_primary_key.sql`](./mysql/04_hidden_primary_key.sql) | Sem PK o InnoDB cria `GEN_CLUST_INDEX` sobre `DB_ROW_ID`; `UNIQUE NOT NULL` vira clustered |
| [`05_update_cost_by_column.sql`](./mysql/05_update_cost_by_column.sql) | `UPDATE` em coluna sem índice toca só o `PRIMARY`; em coluna indexada, mais o índice dela; `UPDATE` da PK e `DELETE` tocam todos |
| [`06_myisam_points_to_row.sql`](./mysql/06_myisam_points_to_row.sql) | MyISAM existe na 8.4, tem a PK como índice à parte e não a carrega nos secundários |

```bash
tools/run src/indexing/mysql_indexing/mysql/00_setup.sql
tools/run src/indexing/mysql_indexing/mysql/02_secondary_index_carries_pk.sql
tools/verify src/indexing/mysql_indexing      # todos, com conferência
```

O `00_setup` carrega as tabelas que os exemplos `01`, `02` e `03` leem; os outros criam as próprias tabelas. Os contadores do exemplo `02` são do servidor inteiro: cada consulta roda 5 vezes e vale a menor contagem. As contagens pontuais usam `eq_range_index_dive_limit = 1`; com o valor padrão, a consulta coberta marca 3 descidas em vez de 1. Os exemplos foram rodados com o `root` do `docker-compose.yml`.

## Verificado em

MySQL 8.4.13 (InnoDB e MyISAM), em 2026-12-30. Os 7 exemplos da pasta passam em `tools/verify src/indexing/mysql_indexing`. Os números da coluna do PostgreSQL foram medidos no PostgreSQL 16.15 pelos exemplos de [`postgres_indexing`](../postgres_indexing).
