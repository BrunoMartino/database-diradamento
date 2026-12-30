# B-tree vs. B+ tree — Indexing

## Intenção

*Entender a estrutura que o `CREATE INDEX` constrói: por que ela é uma árvore larga e baixa, o que muda da B-tree para a B+ tree e qual das duas cada banco usa.*

---

## Regra de conduta

### O que fazer

- B+ tree praticamente sempre vence. Ao criar índice no PostgreSQL ou no MySQL (InnoDB) não há escolha a fazer: o `btree` dos dois já é uma B+ tree com qualquer volume, com valor só nas folhas e folhas ligadas ([`postgresql/02_values_only_in_leaves.sql`](./postgresql/02_values_only_in_leaves.sql), [`postgresql/03_linked_leaves.sql`](./postgresql/03_linked_leaves.sql), [`mysql/02_values_only_in_leaves.sql`](./mysql/02_values_only_in_leaves.sql)).
- Ao implementar a própria estrutura de dados, aí sim escolha: B-tree pura é mais simples de implementar e lida bem com quantidades altas de dados; reserve B+ tree para quantidades enormes de dados e que requerem muita otimização de leitura.
- Trate o índice como uma árvore larga e baixa: cada nó é uma página com centenas de chaves, e descer um nível é um I/O.
- Conte o custo na escrita: balancear a cada insert é I/O, e leitura rápida se paga com escrita mais cara.

### Como fazer

- **Estimar a altura.** O grau sai do tamanho da página dividido pelo tamanho da chave: cabem 407 chaves `bigint` numa página de 8 KB do PostgreSQL ([`02_leaf_split.sql`](../b_tree_step_by_step/postgresql/02_leaf_split.sql)) e até 928 registros numa página interna de 16 KB do InnoDB ([`mysql/01_wide_and_shallow.sql`](./mysql/01_wide_and_shallow.sql)). Com isso, 10 milhões de chaves ficam em 3 níveis ([`postgresql/01_wide_and_shallow.sql`](./postgresql/01_wide_and_shallow.sql)).
- **Escolher chave estreita.** Use inteiro ou UUID nativo no lugar de texto. Com 1 milhão de linhas, o índice do PostgreSQL ocupou 21 MB com inteiro de 8 bytes, 30 MB com UUID nativo e 56 MB com UUID em texto; com texto de 192 caracteres foi a 239 MB e de 3 para 5 níveis ([`postgresql/05_key_width.sql`](./postgresql/05_key_width.sql)), e no InnoDB, de 3 para 4 ([`mysql/04_key_width.sql`](./mysql/04_key_width.sql)).
- **Pedir faixa como faixa.** Escreva `BETWEEN`, ou `>=` e `<`, quando as chaves são vizinhas: a consulta desce a árvore uma vez e anda pelas folhas ligadas. As mesmas 5.000 chaves vizinhas custaram 17 páginas como faixa e 15.001 como lista no PostgreSQL 16 ([`postgresql/04_range_scan.sql`](./postgresql/04_range_scan.sql)); no MySQL 8.4 a lista também desce uma vez por valor ([`mysql/03_range_scan.sql`](./mysql/03_range_scan.sql)), e só o MongoDB 8 e o PostgreSQL 18 a leem com uma descida ([`mongodb/02_range_scan.js`](./mongodb/02_range_scan.js), [`postgresql/06_list_lookup_pg18.sql`](./postgresql/06_list_lookup_pg18.sql)).
- **Olhar a árvore de um índice.** No PostgreSQL, com as extensões `pageinspect` e `pgstattuple` ([`postgresql/02_values_only_in_leaves.sql`](./postgresql/02_values_only_in_leaves.sql)); no MySQL, com `mysql.innodb_index_stats` e `information_schema.INNODB_BUFFER_PAGE` ([`mysql/01_wide_and_shallow.sql`](./mysql/01_wide_and_shallow.sql)). O MongoDB não mostra as páginas, só as estatísticas de `stats({ indexDetails: true })` ([`mongodb/01_wide_and_shallow.js`](./mongodb/01_wide_and_shallow.js)).
- **Montar a árvore passo a passo.** O split deste README é exemplo apenas: para a montagem, siga o tema dedicado, [`b_tree_step_by_step`](../b_tree_step_by_step).

### Quando fazer

- Estime a altura e escolha a largura da chave ao desenhar um índice novo ou ao definir o tipo de uma chave.
- Conte com a travessia em memória quando a chave é estreita: com `bigint`, 99,60% das páginas do índice do PostgreSQL são folhas. Com chave de 192 caracteres a fatia cai para 96,29%, e há mais páginas internas para manter em memória ([`postgresql/05_key_width.sql`](./postgresql/05_key_width.sql)).
- Espere nó interno mais leve que a folha só quando a folha carrega mais que a chave: no índice clustered do InnoDB (17 contra 55 bytes) e no índice com `INCLUDE` do PostgreSQL (15 contra 55). No índice comum de uma coluna do PostgreSQL os dois itens têm 16 bytes, e no secundário do InnoDB o interno é maior, 25 contra 21 ([`postgresql/02_values_only_in_leaves.sql`](./postgresql/02_values_only_in_leaves.sql), [`mysql/02_values_only_in_leaves.sql`](./mysql/02_values_only_in_leaves.sql)).
- A faixa só rende com chaves vizinhas no índice: 5.000 chaves espalhadas custaram uma descida por chave nos três bancos ([`postgresql/04_range_scan.sql`](./postgresql/04_range_scan.sql), [`mysql/03_range_scan.sql`](./mysql/03_range_scan.sql), [`mongodb/02_range_scan.js`](./mongodb/02_range_scan.js)).

### Quando pedir autorização ao desenvolvedor

- Antes de trocar o tipo de uma chave que já existe para deixá-la mais estreita.
- Antes de implementar uma estrutura de índice própria no lugar do índice do banco.
- O que faltar em instruções implícitas ou explícitas nos docs de features deve ser sempre perguntado diretamente ao desenvolvedor como resolver.

---

## Sobre B-tree e B+ tree

B-tree é uma árvore de busca para grandes quantidades de dados.

**Nota:** não é o mesmo que árvore binária de busca. Ao contrário da árvore binária, não pode ficar desbalanceada e aceita mais do que apenas dois nós filhos: árvore mais baixa e mais larga.

### Antipadrão: árvore binária de busca

Embora a solução da árvore binária de busca parta de um princípio correto (raiz 100; maiores à direita, menores à esquerda; buscar 200: uma comparação barata na raiz elimina metade do espaço), o defeito: ela **não se balanceia**. Inserir 1, 2, 3, 4, 5... em ordem degenera numa lista ligada: busca linear, pior que full scan, porque ainda salta de página em página. Banco precisa de árvore que se cure sozinha.

```mermaid
flowchart TD
    subgraph Ruim["Binária desbalanceada: vira lista"]
        A1[1] --> A2[2] --> A3[3] --> A4[4] --> A5[5]
    end
    subgraph Boa["B-tree: larga e balanceada"]
        B0["[2 | 4]"] --> B1["[1]"]
        B0 --> B2["[3]"]
        B0 --> B3["[5]"]
    end
```

### B-tree: a binária generalizada e autobalanceada

- **Muitos filhos por nó**, não dois: 7, 100, 1000. O banco calcula pelo tamanho da página. Cada nó guarda várias chaves ordenadas; o número máximo de chaves é **grau − 1** (grau 3 → até 2 chaves por nó, no exemplo didático). A regra do máximo e do mínimo de chaves por nó está em [`b_tree_step_by_step`](../b_tree_step_by_step).
- **Balanceamento contínuo:** inserir em nó cheio causa **split**: o nó se divide e a chave do meio é **promovida** ao pai. Todas as folhas ficam sempre na mesma profundidade.
- **O custo mora na escrita:** balancear a cada insert é I/O. Leitura rápida se paga com escrita mais cara, e split "às vezes dói" sob escrita intensa.
- **Nó = página:** no PostgreSQL, cada nó é uma página (8 KB) com centenas de elementos: cabem no máximo 407 chaves `bigint`, e numa página interna de 16 KB do InnoDB, até 928 registros ([`02_leaf_split.sql`](../b_tree_step_by_step/postgresql/02_leaf_split.sql), [`mysql/01_wide_and_shallow.sql`](./mysql/01_wide_and_shallow.sql)). Descer um nível = um I/O. Como a árvore é larga, ela é **baixa**: bilhões de chaves a 3–4 níveis da raiz.

> Complemento, medido em [`postgresql/01_wide_and_shallow.sql`](./postgresql/01_wide_and_shallow.sql): com 10 milhões de chaves `bigint` o índice tem 3 níveis, e buscar uma chave toca 3 páginas dele, uma por nível.

### O split: exemplo apenas, seguir arquivo dedicado para montagem

Arquivo dedicado: [`b_tree_step_by_step`](../b_tree_step_by_step).

Inserir 1, 2 cabem no nó. Inserir 3 estoura a cota de 2 chaves → split: 2 é promovido a raiz, 1 vai para a esquerda, 3 para a direita. Depois 4 entra ao lado do 3; inserir 5 estoura de novo → 4 é promovido e a raiz vira `[2 | 4]`.

```mermaid
flowchart TD
    subgraph S1["Insert 1, 2"]
        N1["[1 | 2]"]
    end
    subgraph S2["Insert 3: split, 2 sobe"]
        N2["[2]"] --> N3["[1]"]
        N2 --> N4["[3]"]
    end
    subgraph S3["Insert 4, 5: split, 4 sobe"]
        N5["[2 | 4]"] --> N6["[1]"]
        N5 --> N7["[3]"]
        N5 --> N8["[5]"]
    end
    S1 --> S2 --> S3
```

Raiz `[2 | 4]` define três faixas: ponteiro da esquerda = valores < 2; do meio = entre 2 e 4; da direita = > 4. Buscar 3: raiz → faixa do meio → folha. Dois I/Os e acabou. É busca binária, mas cortando o espaço em centenas de faixas por nível, não em duas.

### Trade-offs importantes

Escrita com I/O fica mais cara e pesada, sofre sob quantidades de escrita intensa.

Na B-tree, cada chave carrega seu valor ao lado, em todos os nós, inclusive nós internos e o root, e o valor depende do tipo de banco:

- **PostgreSQL:** o TID, ponteiro direto para a tupla no heap.
- **MySQL/InnoDB:** o valor da PK (índice secundário). Por isso PK larga, tipo GUID, incha todos os índices, como no tema de indexação do MySQL ([`mysql_indexing`](../mysql_indexing)).

Dois problemas nascem daí:

1. **Página desperdiçada:** valor ocupando espaço no nó interno = menos chaves por página de 8 KB = fanout menor = árvore mais alta = mais I/O por travessia. Na busca, o valor do nó interno é peso morto: você só quer saber para onde descer.
2. **Range vira zigue-zague:** buscar 1, 3 e 5 exige três travessias separadas a partir da raiz. Os valores estão ordenados logicamente, mas fisicamente espalhados; um não aponta para o próximo.

### B+ tree: valor só na folha, folha ligada na próxima

- **Nós internos só com chaves separadoras.** Leves quando a folha carrega mais que a chave → muito mais chaves por página → fanout maior → árvore mais baixa. No índice clustered do InnoDB o registro interno tem 17 bytes e a linha na folha, 55: são 928 separadores por página interna contra 274 linhas por folha ([`mysql/02_values_only_in_leaves.sql`](./mysql/02_values_only_in_leaves.sql)). No índice comum de uma coluna do PostgreSQL, o item interno e o item de folha têm os mesmos 16 bytes, porque o TID é pequeno; com `INCLUDE` são 15 contra 55 ([`postgresql/02_values_only_in_leaves.sql`](./postgresql/02_values_only_in_leaves.sql)).

  No PostgreSQL, com chave estreita, **~99% do índice está nas folhas** (99,60% das páginas com 1 milhão de chaves `bigint`); o 1% interno cabe em memória com folga (índice de 100 GB → ~1 GB de travessia), e I/O só acontece na folha. Com chave de 192 caracteres a fatia de folhas cai para 96,29% ([`postgresql/01_wide_and_shallow.sql`](./postgresql/01_wide_and_shallow.sql), [`postgresql/05_key_width.sql`](./postgresql/05_key_width.sql)).

- **Valores só nas folhas**, com a chave **duplicada** (aparece como separador no pai e de novo na folha). Custo pequeno perto do ganho.
- **Folhas ligadas** por ponteiro para a próxima: achou o início do range, anda sequencialmente pelas folhas ordenadas, sem voltar à raiz.

```mermaid
flowchart TD
    subgraph B["B-tree: valor em todo nó"]
        B0["2→valor | 4→valor"] --> B1["1→valor"]
        B0 --> B2["3→valor"]
        B0 --> B3["5→valor"]
    end
    subgraph BP["B+ tree: valor só na folha"]
        P0["2 | 4<br/>(só separadores)"] --> P1["1→valor"]
        P0 --> P2["3→valor"]
        P0 --> P3["5→valor"]
        P1 -.->|próxima folha| P2
        P2 -.->|próxima folha| P3
    end
```

```mermaid
sequenceDiagram
    participant Q as Query: id BETWEEN 1 AND 5
    participant R as Raiz (em memória)
    participant F as Folhas ligadas
    Q->>R: desce uma vez até o 1
    R->>F: folha [1, 2]
    F->>F: ponteiro → folha [3, 4]
    F->>F: ponteiro → folha [5]
    F-->>Q: range completo, leitura sequencial
```

|                      | B-tree                              | B+ tree                              |
| -------------------- | ----------------------------------- | ------------------------------------ |
| Valor/ponteiro       | Junto da chave em **todos** os nós  | Só nas **folhas**                    |
| Nós internos         | Chave + valor, poucas chaves/página | Só separadores, muitas chaves/página |
| Chaves duplicadas    | Não                                 | Sim (separador + folha)              |
| Folhas ligadas       | Não                                 | Sim                                  |
| Busca pontual        | Pode terminar num nó interno        | Sempre desce até a folha             |
| Range query          | Nova travessia por valor            | Desce uma vez, anda pelas folhas     |
| Travessia em memória | Difícil: valor e chave misturados   | Fácil: internos são ~1% do índice, com chave estreita |

B+ tree praticamente sempre vence; B-tree pura quase não é usada atualmente, mas é mais simples de implementar e lida bem com quantidades altas de dados, e reservamos B+ tree para quantidades enormes de dados e que requerem muita otimização de leitura. Essa escolha é de quem implementa a própria estrutura: para quem escreve `CREATE INDEX` ela não existe, porque o índice `btree` do PostgreSQL e o do InnoDB já são B+ tree com qualquer volume ([`postgresql/02_values_only_in_leaves.sql`](./postgresql/02_values_only_in_leaves.sql), [`postgresql/03_linked_leaves.sql`](./postgresql/03_linked_leaves.sql), [`mysql/02_values_only_in_leaves.sql`](./mysql/02_values_only_in_leaves.sql)).

O grau da árvore não é um número mágico fixo: o banco **deriva** do tamanho da página e do tipo da chave indexada. Chave mais larga → menos chaves por página → árvore mais alta.

O que faltar em instruções implícitas ou explícitas nos docs de features deve ser sempre perguntado diretamente ao desenvolvedor como resolver.

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos carregam índices de 1 e de 10 milhões de chaves e olham as páginas deles: com `pageinspect` e `pgstattuple` no PostgreSQL e com `mysql.innodb_index_stats` e `information_schema.INNODB_BUFFER_PAGE` no MySQL. O MongoDB não mostra as páginas do índice, só as estatísticas de `stats({ indexDetails: true })` e do `explain`.

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 (WiredTiger) |
| --- | --- | --- | --- |
| Como o banco chama o índice | `btree` | `BTREE` | `format=btree` |
| Chaves por página | No máximo 407 `bigint`, em 8 KB | Até 928 registros por página interna, em 16 KB | Não exposto |
| Níveis com 1 e com 10 milhões de chaves inteiras | 3 e 3 | 3 e 3 (índice clustered) | Profundidade 2 e 3 |
| Fatia de páginas folha | 99,60% e 99,64% | 99,84% e 99,89% | Não exposta |
| Valor só nas folhas | Sim: o TID da linha está nas folhas; nas páginas internas, nenhum | Sim: a linha inteira (clustered) ou o valor da PK (secundário) | Só indícios nas estatísticas |
| Página interna mais leve que a folha | Só com `INCLUDE`: 15 contra 55 bytes por item. No índice comum de uma coluna, 16 bytes nos dois | No clustered: 17 contra 55 bytes. No secundário a interna é maior: 25 contra 21 | Não exposto |
| Folhas ligadas | Sim: seguindo `btpo_next` chega-se às 2.733 folhas | Sim: pelo ponteiro do cabeçalho de cada página chega-se às 3.651 folhas | Não observável |
| Faixa de 5.000 chaves vizinhas | 17 páginas | 1 descida, 32 páginas pedidas | 1 descida |
| 5.000 chaves espalhadas, uma a uma | 15.001 páginas (3 por chave) | 5.000 descidas, 20.014 páginas pedidas | 5.000 descidas |
| As 5.000 vizinhas, pedidas em lista | 15.001 páginas. No PostgreSQL 18, 1 descida e 17 páginas | Uma descida por valor (10 descidas num `IN` de 10 valores) | 1 descida |
| Texto de 192 caracteres no lugar do inteiro de 8 bytes | De 21 MB para 239 MB; de 3 para 5 níveis | De 25 MB para 233 MB (índice secundário); de 3 para 4 níveis | De 10,3 MB para 212,0 MB; profundidade de 2 para 3 |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| Carga | Tabelas de 1 e 10 milhões de linhas e a tabela com chaves de várias larguras | [`00_setup.sql`](./postgresql/00_setup.sql) | [`00_setup.sql`](./mysql/00_setup.sql) | [`00_setup.js`](./mongodb/00_setup.js) |
| Árvore larga e baixa | Níveis e fatia de folhas com 1 e 10 milhões de chaves | [`01_wide_and_shallow.sql`](./postgresql/01_wide_and_shallow.sql) | [`01_wide_and_shallow.sql`](./mysql/01_wide_and_shallow.sql) | [`01_wide_and_shallow.js`](./mongodb/01_wide_and_shallow.js) |
| Valor só na folha | Página interna só tem separador; a chave se repete na folha | [`02_values_only_in_leaves.sql`](./postgresql/02_values_only_in_leaves.sql) | [`02_values_only_in_leaves.sql`](./mysql/02_values_only_in_leaves.sql) | (indícios em `01`) |
| Folhas ligadas | Seguindo o ponteiro para a próxima chega-se a todas as folhas | [`03_linked_leaves.sql`](./postgresql/03_linked_leaves.sql) | [`_ibd_pages.py`](./mysql/_ibd_pages.py) (apoio, roda à mão) | (não observável) |
| Range × buscas pontuais | Faixa desce uma vez; lista desce uma vez por chave | [`04_range_scan.sql`](./postgresql/04_range_scan.sql) | [`03_range_scan.sql`](./mysql/03_range_scan.sql) | [`02_range_scan.js`](./mongodb/02_range_scan.js) |
| Largura da chave | Chave larga: menos chaves por página, mais páginas, mais níveis | [`05_key_width.sql`](./postgresql/05_key_width.sql) | [`04_key_width.sql`](./mysql/04_key_width.sql) | [`03_key_width.js`](./mongodb/03_key_width.js) |
| Lista de chaves no PostgreSQL 18 | Lista de vizinhas custa uma descida; o plano mostra `Index Searches` | [`06_list_lookup_pg18.sql`](./postgresql/06_list_lookup_pg18.sql) | | |

```bash
tools/run src/indexing/b_tree_vs_b_plus_tree/postgresql/00_setup.sql
tools/run src/indexing/b_tree_vs_b_plus_tree/postgresql/01_wide_and_shallow.sql
tools/verify src/indexing/b_tree_vs_b_plus_tree      # todos, com conferência
```

Cada banco tem um `00_setup` (12 a 13 milhões de linhas) que os demais arquivos pressupõem. O exemplo `06` cria a própria tabela e roda no serviço `postgres18`. O `_ibd_pages.py` lê o arquivo `.ibd` de dentro do container e fica fora do `tools/verify`.

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30, com tabelas de 1 e 10 milhões de linhas; o exemplo `06` no PostgreSQL 18.7. Os 16 exemplos da pasta passam em `tools/verify src/indexing/b_tree_vs_b_plus_tree` (com os serviços `postgres`, `postgres18`, `mysql` e `mongodb` no ar). Tamanhos, páginas, níveis e planos não dependem da carga da máquina; nenhum tempo foi medido neste tema.
