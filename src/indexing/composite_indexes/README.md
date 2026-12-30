# Índices compostos — Indexing

## Intenção

*Atender com um índice só a consulta que filtra ou ordena por mais de uma coluna, escolhendo a ordem das colunas para o banco descer uma vez até o trecho certo e ler as entradas em sequência, sem filtro depois e sem sort.*

---

## Regra de conduta

### O que fazer

- **Implemente por default.** Diferente de partial indexing, o padrão aqui é implementar: ao mapear queries que filtram ou ordenam por mais de uma coluna, crie o composite quando houver ganho significativo de performance e oportunidade para isso, e avise o desenvolvedor do que foi criado.
- **O ganho tem que aparecer no plano (`EXPLAIN`), não ser presumido.** Na query do texto, o plano perde o filtro e o sort, e a leitura cai de 53 para 23 páginas no PostgreSQL ([`postgresql/01_hot_query.sql`](./postgresql/01_hot_query.sql)).
- Não crie índice simples que já é prefixo de um composto: `(customer_id, status, created_at)` atende tudo que um índice só em `(customer_id)` atende, e manter os dois é pagar duas vezes em todo insert ([`postgresql/08_redundant_prefix_index.sql`](./postgresql/08_redundant_prefix_index.sql)).
- Não crie um composto para cada query: volta o problema de índices demais, em que cada insert e update paga por todos. Na maioria dos casos um índice de uma coluna basta.
- Não desenhe o índice contando com skip scan: o PostgreSQL 16 não tem, o 18 tem e decide por custo, e o MySQL só usa em consulta que cabe inteira no índice ([`postgresql/06_skip_scan_pg18.sql`](./postgresql/06_skip_scan_pg18.sql), [`mysql/05_skip_scan.sql`](./mysql/05_skip_scan.sql)).

### Como fazer

- **Monte a ordem das colunas:** igualdade primeiro, ordenação depois, range por último; a regra completa e a exceção estão no texto. Com `status = 'paid' AND total >= 500 ORDER BY created_at DESC LIMIT 20`, a ordenação antes do range leu 23 páginas, contra 8.201 na ordem inversa ([`postgresql/03_column_order.sql`](./postgresql/03_column_order.sql)).
- **Crie o índice** como no bloco SQL do texto. No MongoDB, como em [`mongodb/01_hot_query.js`](./mongodb/01_hot_query.js):

  ```js
  db.ci_orders.createIndex({ customer_id: 1, status: 1, created_at: 1 });
  ```

- **Confira no `EXPLAIN`** que sumiram o filtro depois do index scan e o sort. PostgreSQL: `Index Scan Backward`, sem `Sort`. MySQL: `Backward index scan`, sem `Using filesort`. MongoDB: `IXSCAN` + `LIMIT`, sem `SORT` (exemplo `01_hot_query` de cada banco).
- **Covering:** no PostgreSQL, `INCLUDE (id, total)` para a query do texto. No MySQL não existe `INCLUDE`: `total` entra na chave, e o `id` já está em todo índice secundário. No MongoDB, `total` na chave e `_id: 0` na projeção (exemplo `04_direction_and_covering` de cada banco).
- **Direção:** declare `ASC`/`DESC` na criação só quando o `ORDER BY` mistura direções. Com `ORDER BY status ASC, created_at DESC`, o índice declarado leu 23 páginas, contra 10.058 do índice todo `ASC` ([`postgresql/04_direction_and_covering.sql`](./postgresql/04_direction_and_covering.sql)).

### Quando fazer

- Quando houver sinal de oportunidade: a query filtra por duas ou mais colunas com igualdade, sempre juntas; filtro + `ORDER BY ... LIMIT` (paginação, "últimos N"); o plano mostra muitas linhas descartadas por filtro depois do index scan, um sort explícito, ou junção de dois índices por bitmap; já existe um índice simples que vira prefixo do composto.
- Só para a família de queries que começa pelo prefixo: o composite é rígido na ordem e não serve para as outras. Filtro só por `status` ou só por `created_at` vai de `Seq Scan`, `ALL` ou `COLLSCAN` (exemplo `02` de cada banco).
- Pese o update em coluna da chave: cada transição de `status` mexe no índice, e no PostgreSQL alterar coluna indexada impede o HOT update e todos os índices da tabela recebem entrada nova ([`postgresql/07_hot_update.sql`](./postgresql/07_hot_update.sql)).
- Pese a largura da chave: cada coluna a mais custa espaço e I/O. Com 600.000 linhas, `(customer_id)` ocupa 7.488 kB e `(customer_id, status, created_at)`, 39 MB ([`postgresql/08_redundant_prefix_index.sql`](./postgresql/08_redundant_prefix_index.sql)).
- No PostgreSQL, conte com o `VACUUM` para o covering render: logo depois de um `UPDATE` nas linhas do cliente o plano teve `Heap Fetches: 39`; depois do `VACUUM`, 0 ([`postgresql/04_direction_and_covering.sql`](./postgresql/04_direction_and_covering.sql)).

### Quando pedir autorização ao desenvolvedor

- Ficam fora do default e seguem a regra geral de perguntar ao desenvolvedor: remover um índice existente que ficou redundante, composto com mais de três colunas, e tabela de escrita intensa com leitura rara.
- Antes de trocar a ordem das colunas de um composto que já existe: as queries que começam pelo prefixo atual deixam de ser atendidas.
- Vale também a regra do assunto para partial + covering: dependem de conhecimento do negócio, fazer só com consentimento do desenvolvedor (ver [`when_to_use_indexing`](../when_to_use_indexing)).
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## Sobre índices compostos

Índice composto (*composite index*) é um índice com mais de uma coluna na chave; no PostgreSQL o nome é *multicolumn index*, no MySQL *multiple-column index*, e em alguns materiais aparece como *concatenated index*.

Por exemplo, uma tabela de pedidos onde a query quente é "os últimos pedidos pagos de um cliente". Com um índice só em `customer_id` e outro só em `status`, o banco usa um deles e filtra o resto na tabela (ou junta os dois por bitmap) e ainda ordena no final; dois índices separados não entregam o que a query pede. O correto aqui seria fazer:

```sql
CREATE INDEX idx_orders_customer_status_created
ON orders (customer_id, status, created_at);
```

para atender:

```sql
SELECT id, total, created_at
FROM orders
WHERE customer_id = 42
  AND status = 'paid'
ORDER BY created_at DESC
LIMIT 20;
```

Assim a B-tree fica ordenada por `customer_id`, dentro de cada cliente por `status`, e dentro de cada status por `created_at`. Resultado: a query desce uma vez até o trecho exato (cliente 42, pagos) e lê as folhas em sequência, já na ordem pedida; sem filtro depois, sem sort, e o `LIMIT 20` para na vigésima entrada em vez de processar tudo.

```mermaid
flowchart LR
    subgraph I["Índice (customer_id, status, created_at)"]
        L1["1º nível de ordenação:<br/>customer_id = 42"] --> L2["dentro do cliente:<br/>status = 'paid'"]
        L2 --> L3["dentro do status:<br/>created_at já em ordem"]
    end
    Q["WHERE customer_id = 42<br/>AND status = 'paid'<br/>ORDER BY created_at DESC"] --> L1
    L3 -->|LIMIT 20| R[(20 entradas lidas em sequência,<br/>sem filtro extra e sem sort)]
```

> Complemento, medido em [`postgresql/01_hot_query.sql`](./postgresql/01_hot_query.sql): 53 páginas lidas com os dois índices simples, com `Filter` e `Sort` no plano; 23 com o composto, sem `Sort`.

### A ordem das colunas define o que o índice atende

É uma lista telefônica ordenada por sobrenome e depois por nome: serve para buscar por sobrenome, ou por sobrenome + nome, e não serve para buscar só pelo nome. O banco consegue usar qualquer **prefixo à esquerda** da chave.

Para o índice `(customer_id, status, created_at)`:

| Filtro da query | O índice atende? |
| --- | --- |
| `customer_id` | Sim, é prefixo |
| `customer_id` + `status` | Sim, é prefixo |
| `customer_id` + `status` + `created_at` | Sim, a chave inteira (range ou `ORDER BY` em `created_at`) |
| `customer_id` + `created_at`, sem `status` | Em parte: no PostgreSQL 16 e no MySQL só `customer_id` estreita a busca, e `created_at` é conferido no trecho; o MongoDB e o PostgreSQL 18 saltam de um `status` para o outro (exemplo `02` de cada banco e `postgresql/06`) |
| só `status` | Não: não é prefixo |
| só `created_at` | Não: não é prefixo |

> Complemento, medido em [`postgresql/02_leftmost_prefix.sql`](./postgresql/02_leftmost_prefix.sql), [`mysql/02_leftmost_prefix.sql`](./mysql/02_leftmost_prefix.sql), [`mongodb/02_prefix.js`](./mongodb/02_prefix.js) e [`postgresql/06_skip_scan_pg18.sql`](./postgresql/06_skip_scan_pg18.sql): as seis linhas foram conferidas com plano. Na quarta, com o cliente de 100.050 pedidos, o PostgreSQL 16 leu 496 páginas de índice contra 4 com o `status` (o 18, 16 páginas), o MySQL leu 100.051 entradas contra 166, e o MongoDB examinou 278 chaves para 273 documentos.

Regra para montar a ordem:

1. **Igualdade primeiro:** colunas comparadas com `=`. Entre elas, vem antes a que aparece em mais queries, para o prefixo ser reaproveitado; seletividade é critério de desempate, não o principal.
2. **Ordenação depois:** a coluna do `ORDER BY`, para o banco ler já ordenado e não precisar de sort.
3. **Range por último:** `>`, `<`, `BETWEEN`. Só a primeira coluna sem igualdade ainda estreita o trecho lido; o que vem à direita dela é conferido dentro do índice, mas não reduz o trecho percorrido. Exceção: range muito seletivo pode valer mais antes da ordenação.

Detalhes que mudam o desenho:

- **Direção:** `ORDER BY created_at DESC` usa o índice acima lido de trás para frente. Declarar `ASC`/`DESC` na criação só é necessário quando o `ORDER BY` mistura direções (`a ASC, b DESC`).
- **Covering:** se tudo que a query pede está no índice, nem a visita à tabela acontece (index-only scan, ver [`postgres_indexing`](../postgres_indexing)). No PostgreSQL, `INCLUDE (id, total)` carrega as colunas na folha sem entrar na ordenação: a query do texto também devolve `id`, e só com `INCLUDE (total)` a visita à tabela continua ([`postgresql/04_direction_and_covering.sql`](./postgresql/04_direction_and_covering.sql)).
- **Skip scan:** o PostgreSQL 18+ consegue usar o índice sem a primeira coluna quando ela tem poucos valores distintos; o 16 não tem ([`postgresql/05_no_skip_scan_pg16.sql`](./postgresql/05_no_skip_scan_pg16.sql), [`postgresql/06_skip_scan_pg18.sql`](./postgresql/06_skip_scan_pg18.sql)). O MySQL 8.0.13+ tem uma versão mais restrita, só para consulta que cabe inteira no índice ([`mysql/05_skip_scan.sql`](./mysql/05_skip_scan.sql)). É otimização do planner, não base para desenhar o índice: aqui o PostgreSQL 18 pula `status` e não pula `customer_id`, e o MySQL 8.4 escolheu skip scan também pulando `customer_id`, com ganho de nenhum a pequeno (158 ms contra 155 ms do índice lido inteiro, 105 contra 117 e 104 contra 145).

### Efeito nas escritas

- Insert → toda linha entra no índice. Aqui não existe condição que deixe linha de fora, como no [parcial](../partial_indexes).
- Update em coluna que faz parte da chave → a entrada sai de um ponto da árvore e entra em outro. No exemplo, `status` muda ao longo da vida do pedido, então cada transição mexe no índice. No PostgreSQL pesa mais: alterar coluna indexada impede o HOT update, e todos os índices da tabela recebem entrada nova.
- Chave mais larga → menos chaves por página → árvore maior (ver [`b_tree_vs_b_plus_tree`](../b_tree_vs_b_plus_tree)). Cada coluna a mais custa espaço e I/O.
- Onde a escrita ganha: um composto bem ordenado substitui índices simples. `(customer_id, status, created_at)` já atende tudo que um índice só em `(customer_id)` atende; manter os dois é pagar duas vezes em todo insert.

> Complemento, medido em [`postgresql/07_hot_update.sql`](./postgresql/07_hot_update.sql): 10.000 updates em `note`, coluna fora de qualquer índice, foram 10.000 HOT, sem entrada nova em nenhum índice. 10.000 updates em `status` foram 0 HOT, e os três índices da tabela ganharam 10.000 entradas cada.

### Principal Trade-off

O composite é rígido na ordem: atende a família de queries que começa pelo prefixo e não serve para as outras. A tentação é criar um composto para cada query, e aí volta o problema de índices demais, em que cada insert e update paga por todos (o caso da Uber no doc do PostgreSQL, em [`postgres_indexing`](../postgres_indexing)). A própria [documentação do PostgreSQL](https://www.postgresql.org/docs/16/indexes-multicolumn.html) pede parcimônia: na maioria dos casos um índice de uma coluna basta, e índice com mais de três colunas dificilmente ajuda fora de um uso muito específico da tabela.

Em compensação o risco é menor que no partial indexing. Não existe condição `WHERE` para a query deixar de casar: quando a query muda, o prefixo costuma continuar atendendo parte dela, e o índice só deixa de servir se a primeira coluna sair do filtro. Por isso ele não depende de hot queries estáveis nem de combinação prévia com UX ou regra de negócio.

Diferente de partial indexing, o padrão aqui é implementar por default: ao mapear queries que filtram ou ordenam por mais de uma coluna, criar o composite quando houver ganho significativo de performance e oportunidade para isso, e avisar o desenvolvedor do que foi criado.

Sinais de oportunidade:

- a query filtra por duas ou mais colunas com igualdade, sempre juntas;
- filtro + `ORDER BY ... LIMIT` (paginação, "últimos N");
- o plano mostra muitas linhas descartadas por filtro depois do index scan, um sort explícito, ou junção de dois índices por bitmap;
- já existe um índice simples que vira prefixo do composto.

O ganho tem que aparecer no plano (`EXPLAIN`), não ser presumido. Ficam fora do default e seguem a regra geral de perguntar ao desenvolvedor: remover um índice existente que ficou redundante, composto com mais de três colunas, e tabela de escrita intensa com leitura rara.

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos repetem a query quente, a tabela de prefixos, a regra de ordem e os efeitos nas escritas em `ci_orders`, com 1.100.000 pedidos: 20.000 clientes com 50 pedidos cada (30 `paid`) e um cliente grande, o 0, com 100.050. A unidade muda de banco para banco: páginas de 8 kB lidas (PostgreSQL), entradas de índice entregues pelo InnoDB (MySQL) e chaves examinadas (MongoDB).

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 |
| --- | --- | --- | --- |
| Nome | *multicolumn index* | *multiple-column index* | *compound index* |
| Query quente com dois índices simples | `Index Scan` em `customer_id` + `Filter` + `Sort`: 53 páginas | `ref` em `customer_id` + `Using where; Using filesort`: 51 entradas | `IXSCAN(customer_id_1)` + `FETCH` + `SORT`: 50 chaves, 50 documentos |
| Query quente com o composto | `Index Scan Backward`, sem `Sort`: 23 páginas | `ref` + `Backward index scan`, sem filesort: 20 entradas | `IXSCAN` + `LIMIT`, sem `SORT`: 20 chaves, 20 documentos |
| `customer_id` + `created_at`, sem `status` (cliente grande) | Percorre o trecho inteiro do cliente: 496 páginas de índice contra 4 com o `status` | `key_len` 4 + `Using index condition`: 100.051 entradas contra 166 | O scan salta entre os valores de `status`: 278 chaves para 273 documentos |
| Só `status` ou só `created_at` | `Seq Scan` | `ALL`; o índice nem entra em `possible_keys` | `COLLSCAN` |
| Ordenação antes do range (`total >= 500`, metade dos pedidos) | 23 páginas contra 8.201 | 41 entradas contra 329.970 | 38 chaves contra 329.969 |
| A exceção: range antes da ordenação (`total >= 999.8`, 0,01%) | 75 páginas contra 1.002 | 72 entradas contra 194.958 | 71 chaves contra 151.302 |
| `ORDER BY status ASC, created_at DESC` | Índice todo `ASC`: `Incremental Sort`, 10.058 páginas. Declarado: 23 | `Using filesort`, 100.051 entradas. Declarado: 20 | `SORT`, 100.050 chaves. Declarado: 20 |
| Covering | `INCLUDE (id, total)` → `Index Only Scan`, `Heap Fetches: 0`: 4 páginas contra 23. O índice vai de 43 MB para 62 MB | Não tem `INCLUDE`: `total` entra na chave → `Using index`. De 30,6 MB para 36,6 MB | `total` na chave e `_id: 0` na projeção → `PROJECTION_COVERED`, 0 documentos lidos. De 14,6 MB para 27,4 MB em disco |
| Skip scan | Não existe no 16. No 18: `Index Searches: 9`, 42 páginas de um índice de 4.097 | Só para consulta covering: 3.023 entradas contra 1.100.002. Com `SELECT *`, `ALL` | Não tem com esse nome; sem prefixo, `COLLSCAN` |
| Update em coluna da chave | Impede o HOT: os três índices da tabela receberam 10.000 entradas | Não medido nesta pasta | Só o índice que contém o campo: 10.000 remoções e 10.000 inserções |
| `(customer_id)` junto do composto, insert de 100.000 linhas | 302.752 registros de WAL só com o composto, 417.168 com os dois | Redo: 14,4 MB com o composto, 17,3 MB com os dois | 100.000 inserções em cada índice |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| Carga | 1.100.000 pedidos, mesmas contagens nos três bancos | [`00_setup.sql`](./postgresql/00_setup.sql) | [`00_setup.sql`](./mysql/00_setup.sql) | [`00_setup.js`](./mongodb/00_setup.js) |
| Query quente | Dois índices simples filtram e ordenam; o composto lê 20 entradas em ordem | [`01_hot_query.sql`](./postgresql/01_hot_query.sql) | [`01_hot_query.sql`](./mysql/01_hot_query.sql) | [`01_hot_query.js`](./mongodb/01_hot_query.js) |
| Prefixo à esquerda | A tabela "o índice atende?", linha por linha | [`02_leftmost_prefix.sql`](./postgresql/02_leftmost_prefix.sql) | [`02_leftmost_prefix.sql`](./mysql/02_leftmost_prefix.sql) | [`02_prefix.js`](./mongodb/02_prefix.js) |
| Ordem das colunas | Igualdade, ordenação, range; a exceção; dois ranges | [`03_column_order.sql`](./postgresql/03_column_order.sql) | [`03_column_order.sql`](./mysql/03_column_order.sql) | [`03_esr.js`](./mongodb/03_esr.js) |
| Direção e covering | `ASC`/`DESC` misturados; query respondida só pelo índice | [`04_direction_and_covering.sql`](./postgresql/04_direction_and_covering.sql) | [`04_direction_and_covering.sql`](./mysql/04_direction_and_covering.sql) | [`04_direction_and_covering.js`](./mongodb/04_direction_and_covering.js) |
| Skip scan | Não existe no PostgreSQL 16; existe no 18; no MySQL só em consulta covering | [`05_no_skip_scan_pg16.sql`](./postgresql/05_no_skip_scan_pg16.sql), [`06_skip_scan_pg18.sql`](./postgresql/06_skip_scan_pg18.sql) | [`05_skip_scan.sql`](./mysql/05_skip_scan.sql) | (ver `02`) |
| HOT update | Alterar coluna da chave atualiza todos os índices | [`07_hot_update.sql`](./postgresql/07_hot_update.sql) | | (ver `05`) |
| Índice redundante | O custo de manter `(customer_id)` junto do composto | [`08_redundant_prefix_index.sql`](./postgresql/08_redundant_prefix_index.sql) | [`06_redundant_prefix_index.sql`](./mysql/06_redundant_prefix_index.sql) | [`05_redundant_prefix_index.js`](./mongodb/05_redundant_prefix_index.js) |

```bash
tools/run src/indexing/composite_indexes/postgresql/00_setup.sql        # a carga vem antes
tools/run src/indexing/composite_indexes/postgresql/01_hot_query.sql
tools/verify src/indexing/composite_indexes                             # todos, com conferência
```

Cada pasta tem um `00_setup` que carrega `ci_orders`; os exemplos seguintes criam e removem os próprios índices. `06_skip_scan_pg18.sql` roda no PostgreSQL 18 (o serviço `postgres18`, que sobe junto com os outros no `docker compose up`) e carrega os próprios dados.

## Verificado em

PostgreSQL 16.15, PostgreSQL 18.7 (só `06_skip_scan_pg18.sql`), MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30. Os 22 exemplos da pasta passam em `tools/verify src/indexing/composite_indexes`. Páginas, entradas e chaves lidas, tamanhos e registros de WAL não dependem da carga da máquina. Os tempos citados (skip scan do MySQL) são mediana de 3 execuções com a tabela em cache e variam de máquina para máquina; o redo do MySQL é um contador global do servidor, medido sem outra carga.
