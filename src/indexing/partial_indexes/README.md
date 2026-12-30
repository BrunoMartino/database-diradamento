# Índices parciais — Indexing

## Intenção

*Indexar só as linhas que as consultas quentes buscam, deixando fora da B-tree a maioria que quase ninguém consulta.*

---

## Regra de conduta

### O que fazer

- **O padrão aqui é sugerir, não implementar.** Mapeie as hot queries quando houver, avise o desenvolvedor e sugira o partial indexing. A regra inteira está em "Quando pedir autorização ao desenvolvedor", abaixo.
- Monitore as hot queries usadas no banco, principalmente armazenando isso em logs: partial indexing funciona muito bem quando temos conhecimento e controle delas, e por isso esse tipo de monitoramento passa a ser crítico para a otimização.
- Sugira o index parcial pelo que ele entrega: tamanho. Com 1% das linhas na condição ele ficou 78 vezes menor no PostgreSQL e 71 no MongoDB, e a busca dos ativos custou o mesmo que pelo index que engloba tudo ([`postgresql/01_size_and_plan.sql`](./postgresql/01_size_and_plan.sql), [`mongodb/01_partial_filter.js`](./mongodb/01_partial_filter.js)).

### Como fazer

- **PostgreSQL:** `CREATE INDEX ... WHERE`, como no bloco SQL do texto. **MongoDB:** a condição vai na opção `partialFilterExpression`, como em [`mongodb/01_partial_filter.js`](./mongodb/01_partial_filter.js):

  ```js
  orders.createIndex({ status: 1 }, { name: "pi_status_active", partialFilterExpression: { status: "active" } });
  ```

- **MySQL:** não existe index parcial; `CREATE INDEX ... WHERE` é erro de sintaxe (`1064`). O que atende a consulta natural, sem reescrita, é o index composto comum de [`mysql/02_alternatives.sql`](./mysql/02_alternatives.sql); index realmente pequeno, só numa tabela separada com as linhas quentes.

  ```sql
  CREATE INDEX pi_orders_customer_status ON pi_orders (customer_id, status);
  ```

- **Escreva na consulta a condição do index.** A busca sem `status = 'active'` varre a tabela, e `status <> 'completed'` também, embora devolva as mesmas linhas ([`postgresql/03_query_must_match.sql`](./postgresql/03_query_must_match.sql), [`mongodb/02_query_must_match.js`](./mongodb/02_query_must_match.js)).
- **Acompanhe se o index continua em uso:** `pg_stat_user_indexes.idx_scan` no PostgreSQL e `$indexStats` no MongoDB, nos mesmos dois exemplos.
- **No MongoDB, não force um index parcial com `hint`:** `find({})` com `hint` devolveu 10.000 documentos de 1.000.000, sem erro ([`mongodb/01_partial_filter.js`](./mongodb/01_partial_filter.js)). E não combine `sparse` com `partialFilterExpression` no mesmo index (erro `67`): `sparse` guarda as mesmas chaves que o parcial com `$exists: true` ([`mongodb/03_sparse_vs_partial.js`](./mongodb/03_sparse_vs_partial.js)).

### Quando fazer

- Quando poucas linhas são muito buscadas e a maioria quase nunca é, como os pedidos ativos de uma tabela em que quase tudo está concluído.
- Só em hot queries estáveis, com pouca ou nenhuma probabilidade de mudança, ou quando é solicitado pelo UX, de forma que o próprio UX ou regra de negócio não venha a matar o partial indexing, direcionando o usuário para queries sem cobertura ou que obrigue a query otimizada atual a mudar de forma significativa.
- Não espere ganho de escrita quando toda linha nasce dentro da condição: o insert de 100.000 pedidos ativos gravou 21 MB de WAL com o parcial e com o index que engloba tudo ([`postgresql/02_write_effects.sql`](./postgresql/02_write_effects.sql)).
- Para unicidade que vale só dentro da condição, como e-mail único entre as contas não apagadas ([`postgresql/04_partial_unique.sql`](./postgresql/04_partial_unique.sql), [`mongodb/05_partial_unique.js`](./mongodb/05_partial_unique.js)). No MySQL, com index funcional único ([`mysql/04_partial_unique.sql`](./mysql/04_partial_unique.sql)).

### Quando pedir autorização ao desenvolvedor

- **Sempre, antes de criar um index parcial.** Diferente de composite indexing, o padrão aqui é mapear hot queries quando houver, avisar o desenvolvedor e sugerir o partial indexing, nunca implementar sem autorização.
- **Partial + covering** dependem de conhecimento do negócio: fazer só com consentimento do desenvolvedor (regra do assunto, em [`when_to_use_indexing`](../when_to_use_indexing)).
- Antes de mudar uma hot query coberta por index parcial, ou a tela ou regra de negócio que a gera: sem a condição no filtro, a consulta deixa de usar o index.
- No MySQL, antes de adotar coluna gerada ou tabela separada no lugar do index parcial: as duas mudam o schema, e a tabela separada passa a ser mantida pela aplicação.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## Sobre índices parciais

Index parcial é um índice com `WHERE` na criação; no SQL Server o nome é *filtered index*. No MongoDB a condição vai na opção `partialFilterExpression` ([`mongodb/01_partial_filter.js`](./mongodb/01_partial_filter.js)). O MySQL não tem: `CREATE INDEX ... WHERE` é erro de sintaxe (`1064`), e o mais próximo, um índice sobre coluna gerada que vale `NULL` fora da condição, fica só 1,85 vez menor e continua com uma entrada por linha ([`mysql/01_no_partial_index.sql`](./mysql/01_no_partial_index.sql), [`mysql/02_alternatives.sql`](./mysql/02_alternatives.sql)).

Por exemplo, uma tabela de pedidos com coluna `status`, onde ativos são poucos e muito buscados, mas concluídos são muitos e pouco buscados: criar aqui um index que englobe tudo não melhora em nada a busca dos ativos em relação ao parcial (85 páginas lidas contra 84, no PostgreSQL) e carrega junto 990.000 entradas dos concluídos, que não aceleram consulta nenhuma. No MySQL e no MongoDB, ao contrário, mata a busca dos concluídos, que passa a ir por ele e fica mais lenta que a varredura da tabela: 1,1 s contra 0,25 s e 0,74 s contra 0,37 s ([`postgresql/01_size_and_plan.sql`](./postgresql/01_size_and_plan.sql), [`mysql/02_alternatives.sql`](./mysql/02_alternatives.sql), [`mongodb/01_partial_filter.js`](./mongodb/01_partial_filter.js)). O correto aqui seria fazer:

```sql
CREATE INDEX idx_orders_active
ON orders (status)
WHERE status = 'active';
```

Assim, só as linhas ativas entram na B-tree. Resultado: índice minúsculo, que pode caber quase inteiro em memória; menos disco, menos memória, busca muito mais rápida que sem index (84 páginas lidas contra 8.324, no PostgreSQL), numa estrutura que não está cheia de concluídos ([`postgresql/01_size_and_plan.sql`](./postgresql/01_size_and_plan.sql)).

```mermaid
flowchart LR
    subgraph T["orders — milhões de linhas"]
        A[Ativos: poucos,<br/>consultados sempre]
        C[Concluídos: quase tudo,<br/>quase nunca buscados]
    end
    A -->|WHERE status = 'active'| I[(Índice parcial<br/>pequeno, em memória)]
    C -.->|fora do índice| X[Sem entrada]
```

> Complemento, medido em [`postgresql/01_size_and_plan.sql`](./postgresql/01_size_and_plan.sql) e [`mongodb/01_partial_filter.js`](./mongodb/01_partial_filter.js), com 1.000.000 de pedidos e 1% ativos: no PostgreSQL o parcial ficou com 10.000 entradas em 88 kB, 78 vezes menor que o index que engloba tudo (6.904 kB); no MongoDB, 64 kB, 71 vezes menor (4.576 kB).

### Efeito nas escritas

- Insert de linha que satisfaz a condição → atualiza o índice. Linha fora da condição → não toca o índice.
- Update que tira a linha da condição (ativo → concluído) → remove a entrada do índice no MongoDB, no próprio update. No PostgreSQL o update não grava nada no índice, e a entrada antiga só sai no `VACUUM` ([`postgresql/02_write_effects.sql`](./postgresql/02_write_effects.sql), [`mongodb/04_write_effects.js`](./mongodb/04_write_effects.js)).
- Nuance: neste exemplo, insert não fica mais rápido, porque todo pedido **nasce ativo**: todo insert continua atualizando o índice. O ganho aqui é tamanho e leitura, não escrita: a leitura ganha da tabela sem index (84 páginas contra 8.324) e empata com o index que engloba tudo (85).

> Complemento, medido em [`postgresql/02_write_effects.sql`](./postgresql/02_write_effects.sql): depois do update de 50.000 ativos para concluídos, o índice parcial continuou com 100.000 entradas até o `VACUUM` remover as 50.000 antigas. Em WAL, o insert de 100.000 concluídos custou 15 MB com o parcial (o mesmo que sem índice) e 22 MB com o cheio; o de 100.000 ativos, 21 MB com um ou com o outro.

### Principal Trade-off

Partial indexing funciona muito bem quando temos conhecimento e controle das "hot queries" que são usadas no banco, e por isso esse tipo de monitoramento passa a ser crítico para a otimização, principalmente armazenando isso em logs. Partial indexing só pode ser usado em hot queries estáveis, com pouca ou nenhuma probabilidade de mudança, ou quando é solicitado pelo UX, de forma que o próprio UX ou regra de negócio não venha a matar o partial indexing, direcionando o usuário para queries sem cobertura ou que obrigue a query otimizada atual a mudar de forma significativa.

> Complemento, medido em [`postgresql/03_query_must_match.sql`](./postgresql/03_query_must_match.sql), com o índice `(customer_id) WHERE status = 'active'`: a busca dos pedidos ativos de um cliente lê 3 páginas; a mesma busca sem `status = 'active'` não usa o parcial e lê 8.324.

Diferente de composite indexing, o padrão aqui é mapear hot queries quando houver, avisar o desenvolvedor e sugerir o partial indexing, nunca implementar sem autorização.

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos repetem o cenário do texto em `pi_orders`, com 1.000.000 de pedidos e 10.000 ativos (1%), e conferem tamanho do índice, plano e o que cada escrita grava. Os tempos são mediana de três execuções e variam de máquina para máquina.

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 |
| --- | --- | --- | --- |
| Existe índice parcial? | Sim: `CREATE INDEX ... WHERE` | Não: `CREATE INDEX ... WHERE` é erro de sintaxe (`1064`) | Sim: opção `partialFilterExpression` |
| Índice cheio em `status` | 1.000.000 de entradas, 6.904 kB | 1.199 páginas-folha, 19.184 kB | 1.000.000 de chaves, 4.576 kB |
| Índice só dos ativos | 10.000 entradas, 88 kB: 78 vezes menor | O mais próximo é indexar uma coluna gerada que vale `NULL` fora da condição: 10.368 kB, 1,85 vez menor, com uma entrada por linha (990.000 com chave `NULL`) | 10.000 chaves, 64 kB: 71 vezes menor |
| Busca dos 10.000 ativos | 84 páginas pelo parcial, 85 pelo cheio, 8.324 sem índice | Pelo índice (`ref`), com o índice em `(status)` ou com o da coluna gerada | 10.000 chaves e 10.000 documentos examinados, pelo parcial ou pelo cheio |
| Busca dos 990.000 concluídos, com o índice cheio criado | O planner ignora o índice: `Seq Scan` | O otimizador usa o índice (`ref`): 1,1 s, contra 0,25 s varrendo a tabela | O índice é usado: 0,74 s, contra 0,37 s do `COLLSCAN` |
| Consulta que não cita a condição | Não usa o parcial | Só usa o índice quem escreve a coluna gerada ou a expressão exata; a consulta natural varre a tabela | Não usa o parcial: `COLLSCAN` |
| Insert fora da condição | Não toca o índice: mesmo WAL que sem índice | Grava uma entrada `NULL`: 11,1 MB de redo por 100.000 linhas, contra 8,1 MB sem índice | Nenhuma chave inserida no parcial |
| Update que tira a linha da condição | Nada é gravado no índice; a entrada antiga sai no `VACUUM` | A entrada troca de chave (de `1` para `NULL`) e o índice não encolhe | A chave é removida no próprio update |
| Unicidade só dentro da condição | `CREATE UNIQUE INDEX ... WHERE`; violação: `23505` | Índice funcional único sobre expressão que vale `NULL` fora da condição; violação: `1062` | `unique` + `partialFilterExpression`; violação: `11000` |
| O índice ainda é usado? | `pg_stat_user_indexes.idx_scan` | `performance_schema.table_io_waits_summary_by_index_usage` (`count_fetch`) | `$indexStats` (`accesses.ops`) |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| Carga | 1.000.000 de pedidos, 1% ativos | [`00_setup.sql`](./postgresql/00_setup.sql) | [`00_setup.sql`](./mysql/00_setup.sql) | [`00_setup.js`](./mongodb/00_setup.js) |
| Tamanho e plano | O parcial guarda só os ativos; a busca dos ativos pelos dois índices; os 99% concluídos | [`01_size_and_plan.sql`](./postgresql/01_size_and_plan.sql) | [`01_no_partial_index.sql`](./mysql/01_no_partial_index.sql) (o erro) e [`02_alternatives.sql`](./mysql/02_alternatives.sql) (o que existe no lugar) | [`01_partial_filter.js`](./mongodb/01_partial_filter.js) |
| Efeito nas escritas | Insert fora e dentro da condição; update que tira a linha da condição | [`02_write_effects.sql`](./postgresql/02_write_effects.sql) | [`03_write_effects.sql`](./mysql/03_write_effects.sql) | [`04_write_effects.js`](./mongodb/04_write_effects.js) |
| A consulta precisa casar | O que usa e o que não usa o índice; contador de uso | [`03_query_must_match.sql`](./postgresql/03_query_must_match.sql) | (em `02_alternatives.sql`) | [`02_query_must_match.js`](./mongodb/02_query_must_match.js) |
| `sparse` × parcial | Mesmas chaves, não se combinam, resultado incompleto com `hint` | | | [`03_sparse_vs_partial.js`](./mongodb/03_sparse_vs_partial.js) |
| Unicidade só dentro da condição | E-mail único entre as contas vivas | [`04_partial_unique.sql`](./postgresql/04_partial_unique.sql) | [`04_partial_unique.sql`](./mysql/04_partial_unique.sql) | [`05_partial_unique.js`](./mongodb/05_partial_unique.js) |

```bash
tools/run src/indexing/partial_indexes/postgresql/00_setup.sql          # a carga vem antes
tools/run src/indexing/partial_indexes/postgresql/01_size_and_plan.sql
tools/verify src/indexing/partial_indexes                               # todos, na ordem, com conferência
```

A carga fica no `00_setup` de cada banco, com as mesmas linhas nos três. Os exemplos de escrita criam as próprias tabelas.

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30. Os 16 exemplos da pasta (três são a carga) passam em `tools/verify src/indexing/partial_indexes`.
