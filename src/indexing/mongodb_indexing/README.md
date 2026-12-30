# Indexação no MongoDB — Indexing

## Intenção

*Saber onde o MongoDB guarda cada índice, para onde ele aponta e o que ele custa em cada escrita e em cada leitura, para ler um `explain` e decidir um índice com números na mão.*

---

## Regra de conduta

### O que fazer

- Trate todo índice de uma coleção comum, inclusive o `_id_`, como chave + RecordId: achou no índice, um salto até o documento (o estágio `FETCH`), a menos que a consulta seja coberta ([`mongodb/02_where_the_index_points.js`](./mongodb/02_where_the_index_points.js)).
- Conte cada índice como uma gravação a mais em todo insert e em todo delete. O update só regrava os índices cuja chave mudou ([`mongodb/07_write_cost.js`](./mongodb/07_write_cost.js)).
- Confirme no `explain("executionStats")` o que o índice fez: quanto mais perto estiverem `nReturned`, `totalKeysExamined` e `totalDocsExamined`, menos trabalho foi jogado fora ([`mongodb/03_read_path.js`](./mongodb/03_read_path.js)).
- Não trate o índice TTL como validade do documento: a consulta continua devolvendo o documento vencido até a passada do monitor, e ele sumiu entre 12 e 62 segundos depois ([`mongodb/05_ttl_index.js`](./mongodb/05_ttl_index.js)).

### Como fazer

- **Cobrir a consulta.** Use no filtro e na projeção só campos da chave do índice e ponha `_id: 0` na projeção, ou inclua o `_id` na chave. O plano troca `FETCH` por `PROJECTION_COVERED` e `totalDocsExamined` vai a 0 ([`mongodb/03_read_path.js`](./mongodb/03_read_path.js)).
- **Ordenar pelo índice.** Ponha o campo da ordenação na chave: com `{ customer_id: 1, created_at: -1 }` o estágio `SORT` some e a leitura para na quinta chave ([`mongodb/03_read_path.js`](./mongodb/03_read_path.js)).
- **Faixa em campo array.** Use `$elemMatch` quando o mesmo elemento tem de estar na faixa: os limites do índice passam a ser `[40, 42]` (9.000 chaves examinadas) em vez de `[-inf, 42]` (128.000). As duas consultas não pedem a mesma coisa ([`mongodb/04_multikey.js`](./mongodb/04_multikey.js)).
- **Criar o índice depois da carga.** O `createIndex` sobre os dados prontos deixou o índice de 2,6 a 5,3 vezes menor que o mesmo índice criado antes da carga e mantido insert a insert ([`mongodb/06_index_sizes.js`](./mongodb/06_index_sizes.js)).
- **Medir.** O tamanho de cada índice está em `stats().indexSizes`, lido depois de `db.adminCommand({ fsync: 1 })` ([`mongodb/06_index_sizes.js`](./mongodb/06_index_sizes.js)). As escritas por índice estão nos contadores de cursor de `stats({ indexDetails: true })` ([`mongodb/07_write_cost.js`](./mongodb/07_write_cost.js)).

### Quando fazer

- Crie índice para filtro seletivo: para 1% da coleção foram 6 ms pelo índice contra 198 ms por `COLLSCAN`. Para 75% da coleção o índice foi usado mesmo assim e perdeu, 272 ms contra 199 ms ([`mongodb/03_read_path.js`](./mongodb/03_read_path.js)).
- Use coleção clusterizada quando a leitura é por `_id` ou por faixa de `_id`: ela dispensa o `_id_` (3.580 kB em 100 mil documentos) e a busca toca uma estrutura só. Em troca, o índice secundário ficou 2,6 vezes maior ([`mongodb/02_where_the_index_points.js`](./mongodb/02_where_the_index_points.js)).
- Conte uma chave por elemento ao indexar campo array (300.000 chaves para 100.000 documentos de três tags), e não espere que o índice devolva o array sem ir ao documento ([`mongodb/04_multikey.js`](./mongodb/04_multikey.js)).
- Use índice TTL quando o campo é uma data e a remoção pode atrasar até uma passada do monitor, que roda a cada 60 segundos ([`mongodb/05_ttl_index.js`](./mongodb/05_ttl_index.js)).

### Quando pedir autorização ao desenvolvedor

- Antes de criar um índice TTL: ele apaga documentos sozinho.
- Antes de criar uma coleção clusterizada: o índice clusterizado não pode ser removido depois (erro `5979800`).
- Antes de remover ou recriar um índice de uma coleção em uso, mesmo que seja para reduzir o tamanho em disco.
- Antes de criar um índice só para cobrir uma consulta: pela regra do assunto, em [`../README.md`](../README.md), índice covering depende de conhecimento do negócio e se faz só com consentimento do desenvolvedor.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

Este tema não tem rascunho de origem: existe para o MongoDB ficar no mesmo nível de [`postgres_indexing`](../postgres_indexing) e [`mysql_indexing`](../mysql_indexing), e o que ele afirma foi medido nos exemplos da pasta.

## Para onde o índice aponta

Uma coleção comum do MongoDB são estruturas separadas dentro do WiredTiger, o motor de armazenamento: uma árvore com os documentos, ordenada por **RecordId**, e uma árvore para cada índice. O RecordId é um inteiro que o servidor dá ao documento na inserção. Ele não é o `_id` e só aparece numa consulta quando se pede com `showRecordId()`.

Cada entrada de índice guarda a chave e o RecordId do documento. Vale para todos os índices, inclusive o de `_id`, que é só mais um índice apontando para a árvore dos documentos.

```mermaid
flowchart LR
    subgraph MG["MongoDB — coleção comum"]
        I0[Índice _id_] -->|RecordId| D[(Documentos<br/>ordenados por RecordId)]
        I1[Índice em customer_id] -->|RecordId| D
        I2[Índice em created_at] -->|RecordId| D
    end
```

### O índice de `_id`

Toda coleção nasce com um índice único em `_id`, chamado `_id_` ([`mongodb/01_id_index.js`](./mongodb/01_id_index.js)):

- `dropIndexes()` remove todos os índices, menos ele.
- Um segundo documento com o mesmo `_id` falha com o erro `11000` (`E11000 duplicate key error`).
- Ele não pode ser removido (`dropIndex("_id_")`: erro `72`) nem escondido (`hideIndex("_id_")`: erro `2`).
- A busca de um documento por `_id` tem um plano próprio no MongoDB 8, o `EXPRESS_IXSCAN`: 1 chave e 1 documento examinados.

### Coleção comum: o índice leva ao RecordId

O RecordId segue a ordem de inserção e não muda quando o documento muda ([`mongodb/02_where_the_index_points.js`](./mongodb/02_where_the_index_points.js)):

| Operação | RecordId |
| --- | --- |
| Inserir `_id: "zeta"`, `"alfa"`, `77`, nessa ordem | 1, 2, 3 |
| Update que aumenta o documento `"zeta"` em 5 kB | continua 1 |
| Apagar `"alfa"` e inserir de novo | 4 |

Os saltos de uma leitura, numa coleção de 500 mil pedidos, contados nos cursores do WiredTiger:

| Consulta | Avanços de cursor no índice | Buscas na árvore dos documentos |
| --- | --- | --- |
| `find({ customer_id: 4242 })`, 25 pedidos | 26 em `customer_id_1` | 25 |
| `find({ _id: 4242 })` | 1 em `_id_` | 1 |

A busca por `_id` também passa por duas estruturas: primeiro o índice `_id_`, depois a árvore dos documentos.

### Coleção clusterizada: o `_id` no lugar do RecordId

Uma coleção criada com `clusteredIndex` guarda os documentos na própria árvore do `_id`:

```js
db.createCollection("mi_events_clustered", { clusteredIndex: { key: { _id: 1 }, unique: true } });
```

```mermaid
flowchart LR
    subgraph MC["MongoDB — coleção clusterizada"]
        S1[Índice em customer_id] -->|valor do _id| C[(Documentos<br/>ordenados por _id)]
        S2[Índice em created_at] -->|valor do _id| C
    end
```

Medido com 100 mil documentos e `_id` do tipo ObjectId:

- `getIndexes()` ainda lista o `_id_`, marcado com `clustered: true`, mas ele não existe como estrutura: `stats().indexSizes` não tem a entrada `_id_`.
- A busca por `_id` toca uma estrutura só: o plano é `EXPRESS_CLUSTERED_IXSCAN`, com 0 chaves de índice e 1 documento examinados. Uma faixa de `_id` é um `CLUSTERED_IXSCAN`, que lê só aquele trecho da coleção.
- O índice secundário continua dando um salto por documento, agora carregando o `_id` em vez do RecordId. Por isso ele cresce.
- O índice clusterizado não pode ser removido (erro `5979800`).

| 100 mil documentos, `_id` ObjectId | Coleção comum | Coleção clusterizada |
| --- | --- | --- |
| Documentos em disco | 2.448 kB | 2.516 kB |
| Índice `_id_` | 3.580 kB | não existe |
| Índice em `customer_id` | 628 kB | 1.652 kB |

A coleção clusterizada economiza um índice inteiro e encurta a busca por `_id`. Em troca, cada índice secundário carrega o `_id` (aqui, 12 bytes) e ficou 2,6 vezes maior.

O desenho da coleção comum é do mesmo tipo que [`postgres_indexing`](../postgres_indexing) descreve para o PostgreSQL: o índice aponta para um identificador interno da linha. O da coleção clusterizada é do tipo que [`mysql_indexing`](../mysql_indexing) descreve para o InnoDB: a tabela é a árvore da chave primária e o índice secundário guarda essa chave.

## O custo aparece na escrita

Medido em [`mongodb/07_write_cost.js`](./mongodb/07_write_cost.js), com os contadores de cursor do WiredTiger lidos antes e depois de cada operação.

**Insert: uma gravação a mais por índice.** Inserindo 100 mil pedidos numa coleção vazia com 0, 1, 3 e 7 índices secundários:

| Índices secundários | Estruturas gravadas por documento | Bytes gravados por documento | Índices em disco | Tempo |
| --- | --- | --- | --- | --- |
| 0 | 2 (coleção e `_id_`) | 178 do documento + 8 de chave | 2.820 kB | 829 ms |
| 1 | 3 | 178 + 15 | 5.268 kB | 1.077 ms |
| 3 | 5 | 178 + 29 | 10.324 kB | 1.528 ms |
| 7 | 9 | 178 + 75 | 20.296 kB | 2.156 ms |

Em bytes, as chaves dos oito índices somam menos que o documento. O que cresce é o número de árvores em que cada insert precisa achar a posição e gravar. As colunas de gravações e de bytes se repetiram em todas as execuções; o tempo é a mediana de três execuções numa máquina ociosa e vale como ordem de grandeza: com 7 índices, a carga levou de 2,5 a 2,9 vezes o tempo da carga sem índice secundário.

**Update: só os índices cuja chave mudou.** Com a coleção em 9 índices (o `_id_`, os sete de um campo e um composto `{ customer_id: 1, status: 1 }`), atualizando 1.000 documentos:

| Operação | Documentos modificados | Índices escritos |
| --- | --- | --- |
| `$set` em `note`, campo sem índice | 1.000 | nenhum |
| `$set` em `region`, campo de um índice | 1.000 | `region_1`: 1.000 chaves removidas e 1.000 inseridas |
| `$set` em `status`, campo de dois índices | 1.000 | `status_1` e `customer_id_1_status_1`: 1.000 removidas e 1.000 inseridas em cada um |
| O mesmo `$set` em `status`, de novo | 0 (`matchedCount` 1.000) | nenhum |
| `deleteMany` | 1.000 apagados | os 9: 1.000 chaves removidas em cada um |

Trocar o valor de um campo indexado é remover a chave antiga e inserir a nova, em cada índice que tem o campo. Os outros índices não são tocados, nem quando o documento cresce: o RecordId para o qual eles apontam continua o mesmo.

## E na leitura

`explain("executionStats")` mostra o plano como uma cadeia de estágios e três números que dizem quanto a consulta trabalhou: `nReturned` (documentos devolvidos), `totalKeysExamined` (chaves de índice lidas) e `totalDocsExamined` (documentos buscados na coleção). Quanto mais perto os três estiverem um do outro, menos trabalho foi jogado fora.

| Estágio | O que significa |
| --- | --- |
| `COLLSCAN` | Lê todos os documentos da coleção |
| `IXSCAN` | Percorre um trecho de um índice; `indexBounds` diz qual trecho |
| `FETCH` | Busca na coleção cada documento apontado pelo estágio de baixo; `filter` traz as condições que o índice não resolveu |
| `PROJECTION_COVERED` | Monta a resposta só com as chaves do índice, sem `FETCH` |
| `PROJECTION_SIMPLE` | Monta a resposta a partir do documento buscado |
| `SORT` | Ordena em memória o que veio de baixo |
| `LIMIT` | Para depois de N resultados |
| `COUNT_SCAN` | Conta chaves de índice sem buscar documento |
| `EXPRESS_IXSCAN` | Busca de um documento por igualdade no `_id` |
| `EXPRESS_CLUSTERED_IXSCAN`, `CLUSTERED_IXSCAN` | Busca por `_id` em coleção clusterizada, direto na árvore dos documentos |

```mermaid
flowchart TD
    Q[Consulta com filtro] --> A{Existe índice que<br/>atende o filtro?}
    A -->|Não| C[COLLSCAN<br/>lê todos os documentos]
    A -->|Sim| B{A resposta precisa de campo<br/>fora da chave do índice?}
    B -->|Sim, ou a projeção inclui o _id| F[IXSCAN + FETCH<br/>índice → RecordId → documento]
    B -->|Não, e a projeção exclui o _id| P[PROJECTION_COVERED<br/>resolve dentro do índice]
```

Os caminhos, medidos em 500 mil pedidos ([`mongodb/03_read_path.js`](./mongodb/03_read_path.js)); o cliente 4242 tem 25 pedidos, 19 deles pagos:

| Consulta | Plano | Chaves | Documentos | Devolvidos |
| --- | --- | --- | --- | --- |
| `find({ customer_id: 4242 })`, sem índice no campo | `COLLSCAN` | 0 | 500.000 | 25 |
| A mesma, com índice `{ customer_id: 1 }` | `FETCH <- IXSCAN` | 25 | 25 | 25 |
| `find({ customer_id: 4242, status: "paid" })` | `FETCH <- IXSCAN`, com `filter` em `status` | 25 | 25 | 19 |
| `find({ customer_id: 4242 }, { _id: 0, customer_id: 1 })` | `PROJECTION_COVERED <- IXSCAN` | 25 | 0 | 25 |
| `find({ customer_id: 4242 }, { customer_id: 1 })` | `PROJECTION_SIMPLE <- FETCH <- IXSCAN` | 25 | 25 | 25 |
| `count({ customer_id: 4242 })` | `COUNT <- COUNT_SCAN` | 26 | 0 | (conta) |

**Consulta coberta.** Quando o filtro e a projeção só usam campos da chave do índice, o plano troca `FETCH` por `PROJECTION_COVERED` e `totalDocsExamined` vai a zero. Duas coisas quebram a cobertura:

- **Não excluir o `_id`.** A projeção devolve o `_id` por padrão, e ele não está no índice: o índice guarda o RecordId. A projeção precisa de `_id: 0`, ou o `_id` precisa entrar na chave (`{ customer_id: 1, _id: 1 }` cobriu a projeção com `_id`). Vale também na coleção clusterizada: com projeção `{ _id: 1, customer_id: 1 }` o plano medido foi `FETCH`.
- **Pedir um campo fora da chave.** Projetar `total` com índice só em `customer_id` volta ao `FETCH`; com o índice `{ customer_id: 1, total: 1 }` a consulta fica coberta de novo.

**Ordenação.** Com índice só em `customer_id`, `sort({ created_at: -1 }).limit(5)` busca os 25 pedidos do cliente e ordena em memória (`SORT <- FETCH <- IXSCAN`). Com `{ customer_id: 1, created_at: -1 }` o estágio `SORT` some e a leitura para na quinta chave (`LIMIT <- FETCH <- IXSCAN`, 5 chaves, 5 documentos). A ordem dos campos de um índice composto está em [`composite_indexes`](../composite_indexes).

**Se existe índice que atende o filtro, ele é usado.** `find({ status: "paid" })` devolve 75% da coleção e o plano foi `FETCH <- IXSCAN`: 375.000 chaves e 375.000 buscas de documento, sem nenhum plano rejeitado. Em tempo no servidor (mediana de três execuções, dados em memória, máquina ociosa): 272 ms pelo índice e 199 ms com o `COLLSCAN` forçado por `hint({ $natural: 1 })`. Para `status: "pending"` (1% da coleção), 6 ms pelo índice e 198 ms por `COLLSCAN`. Quando vale ter o índice está em [`when_to_use_indexing`](../when_to_use_indexing).

## Índice multikey

Índice num campo array guarda uma chave por elemento, não uma por documento. Não há sintaxe própria: basta o campo indexado ter um array em algum documento. Medido em 100 mil artigos com três tags e três notas cada ([`mongodb/04_multikey.js`](./mongodb/04_multikey.js)):

- **Tamanho.** O índice de `author_id` tem 100.000 chaves; o de `tags`, 300.000. O de `scores` tem 296.000: elemento repetido dentro do mesmo array vira uma chave só.
- **No `explain`.** O `IXSCAN` vem com `isMultiKey: true`. O índice vira multikey quando entra o primeiro documento com array e continua marcado depois que esse documento é removido.
- **Cobertura.** O índice não devolve o campo array sem ir ao documento: `find({ tags: "tag07" }, { _id: 0, tags: 1 })` deu `PROJECTION_SIMPLE <- FETCH <- IXSCAN`, com 6.000 documentos examinados. Filtrar pelo array e devolver só um campo escalar do mesmo índice composto foi coberto.
- **Faixa.** Em `{ scores: { $gte: 40, $lte: 42 } }` só um dos limites vira limite de busca no índice (`[-inf, 42]`), e o outro vira filtro no `FETCH`: 128.000 chaves examinadas para 78.000 documentos, porque um elemento pode satisfazer `>= 40` e outro `<= 42`. Com `$elemMatch`, o mesmo elemento tem de estar na faixa: limites `[40, 42]`, 9.000 chaves e 9.000 documentos.
- **Composto.** Um índice composto aceita no máximo um campo array por documento: os dois campos como array no mesmo documento falham com o erro `171` (`cannot index parallel arrays`).

## Índice TTL

Um índice de um campo só, criado com `expireAfterSeconds`, faz o servidor apagar o documento quando a data do campo fica mais velha que o prazo ([`mongodb/05_ttl_index.js`](./mongodb/05_ttl_index.js)):

```js
db.mi_sessions.createIndex({ created_at: 1 }, { expireAfterSeconds: 5 });  // 5 s depois de created_at
db.mi_tokens.createIndex({ expires_at: 1 }, { expireAfterSeconds: 0 });    // na data de expires_at
```

- **A remoção não é imediata.** Quem apaga é um monitor em segundo plano que passa a cada 60 segundos (`ttlMonitorSleepSecs`). Um documento que venceu 5 s depois de inserido sumiu entre 12 e 62 segundos depois, em dez execuções. Até lá, a consulta continua devolvendo o documento vencido.
- **O campo tem de ser data.** Documento com texto ou número no campo, ou sem o campo, nunca vence. Num array de datas vale a mais antiga.
- **Limites.** Índice composto não aceita TTL (erro `67`), nem o índice de `_id` (erro `197`).
- O prazo muda com `collMod`, sem recriar o índice, e fora o prazo ele serve às consultas como um índice comum.

## Quanto os índices ocupam

`stats()` devolve o tamanho em disco de cada índice em `indexSizes` e a soma em `totalIndexSize`. Em 500 mil pedidos, com sete índices de um campo e um composto ([`mongodb/06_index_sizes.js`](./mongodb/06_index_sizes.js)):

| Estrutura | Em disco |
| --- | --- |
| Documentos (84.652 kB sem compressão) | 28.344 kB |
| `_id_` | 14.432 kB |
| `customer_id_1` (20 mil valores) | 3.060 kB |
| `seller_id_1` (2 mil valores) | 2.972 kB |
| `product_id_1` (5 mil valores) | 3.008 kB |
| `region_1` (5 valores) | 2.540 kB |
| `channel_1` (4 valores) | 2.616 kB |
| `status_1` (4 valores) | 2.396 kB |
| `created_at_1` (500 mil valores) | 5.672 kB |
| `customer_id_1_status_1_created_at_1` | 7.088 kB |
| **`totalIndexSize`** | **43.784 kB** |

- **Os índices juntos passam do tamanho dos documentos em disco.** A coleção é criada com `block_compressor=snappy`; os índices, sem compressor de bloco, só com `prefix_compression=true` (está no `creationString` de `stats()`).
- **Poucos valores distintos, índice menor.** O índice de `status` (4 valores) ocupa 2.396 kB e o de `created_at` (500 mil valores), 5.672 kB. Recriados com `prefix_compression=false`, o de `status` vai a 6.720 kB e o de `created_at` a 7.904 kB.
- **O mesmo índice sai menor quando é construído de uma vez.** Com 200 mil pedidos, o índice criado depois da carga ocupou bem menos que o criado antes dela, que recebeu as chaves insert a insert:

| Índice | Criado depois da carga | Criado antes da carga |
| --- | --- | --- |
| `customer_id_1` | 1.172 kB | 5.380 kB (4,6 vezes) |
| `status_1` | 1.052 kB | 4.628 kB (4,4 vezes) |
| `created_at_1` | 2.176 kB | 5.760 kB (2,6 vezes) |

Em dez execuções, a razão ficou sempre entre 2,6 e 5,3 vezes. Remover e recriar o índice na coleção que cresceu por insert devolveu o tamanho menor (1.172 kB). Não foi verificado por que a diferença existe nem se o índice mantido por insert encolhe sozinho com o tempo.

---

## O que os exemplos provam

Os exemplos conferem o que não depende de carga: estágios do plano, chaves e documentos examinados, tamanhos e contadores de cursor do WiredTiger. Tempo é impresso, não conferido. As colunas do PostgreSQL e do InnoDB vêm dos exemplos de [`postgres_indexing`](../postgres_indexing) e [`mysql_indexing`](../mysql_indexing).

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8, coleção comum | MongoDB 8, coleção clusterizada |
| --- | --- | --- | --- | --- |
| Onde mora a linha ou o documento | No heap, separado de todos os índices | Nas folhas do índice da PK | Numa árvore ordenada por RecordId | Numa árvore ordenada por `_id` |
| O que o índice secundário guarda | O TID da linha | O valor da PK | Chave + RecordId | Chave + `_id` |
| Índice da chave primária | Mais um índice apontando para o heap | É a própria tabela | Estrutura própria e obrigatória (`_id_`) | Não existe como estrutura: é a própria coleção |
| Busca pela chave primária | 4 páginas: 3 do índice + 1 do heap | 1 descida de árvore | Duas estruturas: `_id_` e depois os documentos | Uma estrutura |
| Chave primária devolvida só pelo índice secundário | Não: vai ao heap | Sim: `Using index` | Não: `FETCH`, a menos que o `_id` esteja na chave | Não: `FETCH` |
| Update de campo sem índice | HOT (nenhum índice) se couber na página; senão, todos | Só o índice da PK | Nenhum índice escrito | Não medido |
| Update de campo indexado | Todos os índices | O índice da PK e o da coluna | Só os índices que têm o campo | Não medido |
| Delete | Só o heap; os índices ficam para o `VACUUM` | Todos os índices | Todos os índices | Não medido |
| Chave primária dentro do índice secundário | Não: com PK larga o secundário fica do mesmo tamanho | Sim: com PK UUID em texto, cada secundário fica de 2,4 a 2,5 vezes maior | Não: 628 kB em 100 mil documentos com ObjectId | Sim: 1.652 kB, 2,6 vezes maior |

| Exemplo | O que prova |
| --- | --- |
| [`00_setup.js`](./mongodb/00_setup.js) | Carga: 500 mil pedidos em `mi_orders`, só com o índice de `_id` |
| [`01_id_index.js`](./mongodb/01_id_index.js) | O `_id_` existe sempre, é único, não pode ser removido nem escondido; `EXPRESS_IXSCAN` |
| [`02_where_the_index_points.js`](./mongodb/02_where_the_index_points.js) | RecordId na coleção comum, `_id` na clusterizada; saltos contados por estrutura |
| [`03_read_path.js`](./mongodb/03_read_path.js) | `COLLSCAN`, `IXSCAN` + `FETCH`, consulta coberta e o que quebra a cobertura |
| [`04_multikey.js`](./mongodb/04_multikey.js) | Uma chave por elemento, limites de faixa, cobertura, arrays paralelos |
| [`05_ttl_index.js`](./mongodb/05_ttl_index.js) | Remoção pelo monitor, com atraso; o campo tem de ser data |
| [`06_index_sizes.js`](./mongodb/06_index_sizes.js) | `indexSizes`, compressão de prefixo, índice construído de uma vez ou por insert |
| [`07_write_cost.js`](./mongodb/07_write_cost.js) | Insert com 0, 1, 3 e 7 índices; quais índices um update e um delete escrevem |

```bash
tools/run src/indexing/mongodb_indexing/mongodb/00_setup.js       # uma vez, antes dos outros
tools/run src/indexing/mongodb_indexing/mongodb/07_write_cost.js
tools/verify src/indexing/mongodb_indexing                        # todos, com conferência
```

O `05_ttl_index.js` espera a passada do monitor de TTL e leva pouco mais de um minuto. Os índices medidos são criados pela função `createIndexInBulk` de [`_helpers.js`](./mongodb/_helpers.js), que refaz o índice quando o servidor não consegue carregá-lo em massa.

## Verificado em

MongoDB 8.3.18 (replica set de um nó, cache do WiredTiger de 1 GB), em 2026-12-30. Os 8 exemplos da pasta passam em `tools/verify src/indexing/mongodb_indexing`. Contagens de chaves, documentos e gravações se repetiram em todas as execuções. Tamanhos em disco são da última execução e variam pouco; os tempos são medianas de três execuções numa máquina ociosa e mudam de máquina para máquina.
