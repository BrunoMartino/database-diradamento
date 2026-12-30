# Database Diradamento — boas práticas de banco de dados, testadas

[English version](./README-ENG.md)

Documentação prática de como agir em cada situação de banco de dados: race conditions, indexação, performance, connection pooling e cache. Pensada para **ensinar agentes de IA e pessoas a escrever acesso a dados correto, rápido e auditável**.

Cada tema explica o problema, mostra a solução e traz exemplos executáveis em **SQL para PostgreSQL**, **SQL para MySQL** e **MongoDB**. Nos assuntos que são código de aplicação (cache e connection pooling), os exemplos estão em **Go**, **Python**, **PHP** e **TypeScript**.

Cada tema é um guia: diz o que fazer, como fazer, quando fazer e quando pedir autorização ao desenvolvedor. O texto parte das notas de estudo do mantenedor. Os exemplos foram executados contra os bancos de verdade, e onde as notas não batiam com o que foi medido, vale o que foi medido. Qualquer pessoa pode repetir a conferência com um comando.

---

## Para que serve

Use este material como referência de consulta contínua ao escrever ou revisar código que fala com banco de dados:

| Objetivo | Como este repo ajuda |
| --- | --- |
| Decisão certa sob concorrência | Mostra o bug acontecendo e cada correção funcionando, com duas sessões de verdade |
| Regras de conduta explícitas | Cada tema diz o padrão a seguir e quando parar e perguntar ao desenvolvedor |
| Diferenças entre bancos | O mesmo cenário em PostgreSQL, MySQL e MongoDB, com o que muda de um para o outro |
| Afirmação conferível | Todo exemplo roda e confere o próprio resultado; nada é "de memória" |
| Ensino dirigido a IAs | Linguagem e estrutura pensadas para serem indexadas e consultadas a cada tarefa |

**Inclua este repositório (ou este README + a pasta `src/`) como documentação de sempre consulta** em:

- **Claude** (Project knowledge / CLAUDE.md apontando para cá)
- **GPT Codex** (custom instructions / docs anexados)
- **Cursor IDE** (Rules, Docs, ou `@` deste projeto em cada tarefa que toque banco de dados)

A regra prática: *antes de escrever uma transação, criar um índice, paginar uma consulta, configurar um pool ou pôr um cache na frente do banco, consulte o tema correspondente, siga a regra de conduta dele e espelhe o exemplo do banco ou da linguagem alvo.*

---

## O que este material é — e o que não é

**É**

- Catálogo didático de problemas recorrentes de banco de dados e da solução de cada um
- Conjunto de regras de conduta: o que fazer por padrão e o que perguntar antes de fazer
- Exemplos pequenos, executáveis e comparáveis entre PostgreSQL, MySQL e MongoDB
- Registro do comportamento **medido** de cada banco, com a versão em que foi medido

**Não é**

- Manual de administração de banco (backup, replicação, alta disponibilidade, tuning de servidor)
- Benchmark: os tempos servem para comparar ordens de grandeza na mesma máquina, não para prever a sua
- Cobertura de todos os bancos e versões: o que vale é o que está em "Verificado em" de cada tema
- Substituto de medir no seu sistema: plano de tabela pequena não vale para tabela grande

---

## Assuntos e temas

### Race conditions — [`src/race_conditions`](./src/race_conditions)

| Tema | Pasta |
| --- | --- |
| Atomicidade | [`atomicity`](./src/race_conditions/atomicity) |
| Consistência | [`consistency`](./src/race_conditions/consistency) |
| Isolamento e fenômenos de leitura | [`isolation`](./src/race_conditions/isolation) |
| Durabilidade | [`durability`](./src/race_conditions/durability) |
| Repeatable read | [`repeatable_read`](./src/race_conditions/repeatable_read) |
| Serializable | [`serializable`](./src/race_conditions/serializable) |
| Chave única sob concorrência | [`unique_key_concurrency`](./src/race_conditions/unique_key_concurrency) |
| Lock pessimista e lock otimista | [`concurrency_control`](./src/race_conditions/concurrency_control) |
| O problema do último item | [`last_item_problem`](./src/race_conditions/last_item_problem) |
| `SELECT ... FOR UPDATE` e fila de jobs | [`select_for_update`](./src/race_conditions/select_for_update) |
| Verificar ausência antes de criar | [`check_for_absence`](./src/race_conditions/check_for_absence) |
| Deadlocks | [`deadlocks`](./src/race_conditions/deadlocks) |
| Advisory locks | [`advisory_locks`](./src/race_conditions/advisory_locks) |
| Upsert atômico | [`atomic_upsert`](./src/race_conditions/atomic_upsert) |

### Indexação — [`src/indexing`](./src/indexing)

| Tema | Pasta |
| --- | --- |
| Quando usar índice | [`when_to_use_indexing`](./src/indexing/when_to_use_indexing) |
| B-tree e B+ tree | [`b_tree_vs_b_plus_tree`](./src/indexing/b_tree_vs_b_plus_tree) |
| B-tree passo a passo | [`b_tree_step_by_step`](./src/indexing/b_tree_step_by_step) |
| Índices no PostgreSQL | [`postgres_indexing`](./src/indexing/postgres_indexing) |
| Índices no MySQL | [`mysql_indexing`](./src/indexing/mysql_indexing) |
| Índices no MongoDB | [`mongodb_indexing`](./src/indexing/mongodb_indexing) |
| Índice parcial | [`partial_indexes`](./src/indexing/partial_indexes) |
| Índice composto | [`composite_indexes`](./src/indexing/composite_indexes) |

### Performance — [`src/performance`](./src/performance)

| Tema | Pasta |
| --- | --- |
| `EXPLAIN` | [`explain`](./src/performance/explain) |
| `EXPLAIN ANALYZE` | [`explain_analyze`](./src/performance/explain_analyze) |
| Paginação | [`pagination`](./src/performance/pagination) |
| Vacuum | [`vacuum`](./src/performance/vacuum) |

### Connection pooling — [`src/connection_pooling`](./src/connection_pooling)

| Tema | Pasta |
| --- | --- |
| Pool contra conexão nova a cada requisição | [`pool_vs_new_connection`](./src/connection_pooling/pool_vs_new_connection) |
| Transação em conexão de pool | [`pooled_transactions`](./src/connection_pooling/pooled_transactions) |
| Dimensionamento do pool | [`pool_sizing`](./src/connection_pooling/pool_sizing) |

### Cache — [`src/cached_data`](./src/cached_data)

| Tema | Pasta |
| --- | --- |
| Cache-aside | [`cache_aside`](./src/cached_data/cache_aside) |
| Write-through | [`write_through`](./src/cached_data/write_through) |
| Write-back | [`write_back`](./src/cached_data/write_back) |
| Cache stampede | [`cache_stampede`](./src/cached_data/cache_stampede) |
| Cache temporal e LRU | [`lru_eviction`](./src/cached_data/lru_eviction) |
| Cache espacial | [`spatial_locality`](./src/cached_data/spatial_locality) |
| Cache distribuído | [`distributed_cache`](./src/cached_data/distributed_cache) |

Cada assunto tem um `README.md` de visão geral e cada tema tem o seu, com intenção, regra de conduta (o que fazer, como fazer, quando fazer e quando pedir autorização ao desenvolvedor), a explicação do tema e, no fim, o que os exemplos provam em cada banco.

---

## Regras de conduta

Cada tema abre com a regra de conduta dele, em quatro partes: o que fazer, como fazer, quando fazer e quando pedir autorização ao desenvolvedor. Este é o resumo das duas pontas, o padrão e o que se pergunta antes; o como e o quando estão no tema.

**Race conditions**

| Situação | O que fazer | Pergunte ao desenvolvedor antes de | Tema |
| --- | --- | --- | --- |
| Duas transações disputam a mesma linha | **Lock pessimista, sempre.** Congestão crônica de escrita é falha no modelo de dados, não é a troca do lock que resolve | Usar lock otimista, em qualquer forma: só quando o desenvolvedor falar de forma explícita que pode | [`concurrency_control`](./src/race_conditions/concurrency_control) |
| Transação que movimenta estoque, cargas, dinheiro, documento fiscal ou contábil | **Tudo ou nada:** se uma query falha, a transação inteira faz rollback. No MySQL o rollback é da aplicação: o erro desfaz só o comando, e um `COMMIT` em seguida grava a metade | Tratar uma operação dessas como lote com falha parcial | [`atomicity`](./src/race_conditions/atomicity) |
| Demais dados, gravados em lote | A falha de um item não mata o lote: o item com mais de 3 tentativas em erro falha na hora, o erro vai para o log, o lote segue para o próximo item, e a resposta final traz quantos no lote, quantos sucessos, quantas falhas e o log de cada falha | Escolher o nível de atomicidade, quando a feature não o deixa explícito | [`atomicity`](./src/race_conditions/atomicity) |
| Nível de isolamento | Escolher por transação, sem trocar o padrão do banco, e conferir o padrão do banco em uso: `READ COMMITTED` no PostgreSQL, `REPEATABLE READ` no MySQL | Escolher o nível, quando ele não está descrito; usar `READ UNCOMMITTED`; trocar o padrão do banco | [`isolation`](./src/race_conditions/isolation) |
| Consistência de dados | No core do produto (estoque, produtos, dinheiro, impostos, documentos contábeis) a consistência é exigida por padrão | Trocar consistência por velocidade numa métrica menos importante; servir de uma versão atrasada uma leitura que hoje vem em dia | [`consistency`](./src/race_conditions/consistency) |
| A leitura precisa ver na hora o que acabou de ser commitado? | Sim para core, dinheiro, fiscal e contábil, e sempre que há um banco só. Com líder e seguidor, provavelmente não: o trabalho é um esquema stale/fresh eficiente | Ligar replicação síncrona num banco em uso | [`consistency`](./src/race_conditions/consistency) |
| Onde guardar o que foi commitado | Em banco durável. Redis, Memcached, storage do navegador e cookies não executam nem armazenam transações: são cache, principalmente de leitura | Afrouxar a durabilidade do banco (`synchronous_commit = off` e equivalentes) | [`durability`](./src/race_conditions/durability) |
| Transação real em `REPEATABLE READ` | Obrigar primeiro o lock, antes de executar: o da tabela no PostgreSQL, o da linha no MySQL, um documento de guarda no MongoDB | Pôr a transação em `REPEATABLE READ` sem a feature pedir | [`repeatable_read`](./src/race_conditions/repeatable_read) |
| O resultado tem de ser o de uma transação depois da outra | `SERIALIZABLE`, com retry em toda transação: `40001` no PostgreSQL, deadlock `1213` no MySQL, `WriteConflict` no MongoDB | Usar `SERIALIZABLE` sem a feature pedir, ou no lugar do lock pessimista | [`serializable`](./src/race_conditions/serializable) |
| Dois inserts disputam a mesma chave | Deixar a constraint única decidir e tratar o erro de quem perde: `23505` no PostgreSQL, `1062` no MySQL, `11000` no MongoDB | Criar constraint `UNIQUE` numa tabela que já existe | [`unique_key_concurrency`](./src/race_conditions/unique_key_concurrency) |
| Último item em estoque | Nunca confiar na leitura que a aplicação fez: update atômico condicional para decremento simples, ou travar a linha antes de decidir | Criar `CHECK` ou validator numa tabela que já tem dados | [`last_item_problem`](./src/race_conditions/last_item_problem) |
| Ler, verificar e modificar; fila de jobs | `SELECT ... FOR UPDATE` dentro de transação curta; `FOR UPDATE SKIP LOCKED` na fila | Definir o que responder a quem encontra a linha ocupada; mudar o tempo limite de lock no servidor | [`select_for_update`](./src/race_conditions/select_for_update) |
| Verificar ausência antes de criar | Constraint única quando a regra é unicidade; sem constraint natural, advisory lock ou uma linha comum travada antes de verificar | Serializar um fluxo de propósito, aceitando perder paralelismo | [`check_for_absence`](./src/race_conditions/check_for_absence) |
| Transação que trava mais de uma linha | Travar sempre na mesma ordem, manter a transação curta e deixar a aplicação pronta para repetir a transação | Pôr retry automático em transação que também age fora do banco; definir o limite de tentativas | [`deadlocks`](./src/race_conditions/deadlocks) |
| Coordenação que não é sobre uma linha | Advisory lock com chave lógica: no PostgreSQL, a versão transacional; no MySQL, `GET_LOCK` solto em todo caminho, inclusive o de erro | Serializar um fluxo inteiro com mutex | [`advisory_locks`](./src/race_conditions/advisory_locks) |
| Contador, ou criar se não existir | Upsert atômico, sem leitura prévia, com índice único na chave | Decidir o que a operação repetida responde | [`atomic_upsert`](./src/race_conditions/atomic_upsert) |

**Indexing**

| Situação | O que fazer | Pergunte ao desenvolvedor antes de | Tema |
| --- | --- | --- | --- |
| Criar um índice | Seletividade manda: índice para a consulta que devolve uma ou poucas linhas; colunas na ordem igualdade, ordenação, faixa; olhar a distribuição real dos valores antes; não indexar onde um valor domina a tabela | Criar índice em tabela de escrita intensa e leitura rara; remover um índice existente | [`when_to_use_indexing`](./src/indexing/when_to_use_indexing) |
| Índice composto | **Implementar por padrão** quando o ganho aparece no `EXPLAIN`, e avisar o desenvolvedor do que foi criado | Remover índice que ficou redundante; criar composto com mais de três colunas; trocar a ordem das colunas de um composto que já existe | [`composite_indexes`](./src/indexing/composite_indexes) |
| Índice parcial | Mapear as hot queries, avisar o desenvolvedor e **sugerir** | Criar: **nunca implementar sem autorização.** Parcial + covering, só com consentimento | [`partial_indexes`](./src/indexing/partial_indexes) |
| Chave primária no InnoDB | Não atualizar o valor da PK. Definir sempre a PK e preferir PK estreita: ela é copiada para todos os índices secundários | Trocar a PK de uma tabela que já existe | [`mysql_indexing`](./src/indexing/mysql_indexing) |
| Muitos índices no PostgreSQL | Contar cada índice como trabalho a mais na escrita: o `INSERT` e o `UPDATE` de coluna indexada escrevem em todos | Remover um índice existente; mudar o `fillfactor` de uma tabela que já existe | [`postgres_indexing`](./src/indexing/postgres_indexing) |
| Índices no MongoDB | Contar cada índice como uma gravação a mais em todo insert e delete, e conferir no `explain("executionStats")` o que o índice fez | Criar índice TTL (apaga documentos sozinho) ou coleção clusterizada | [`mongodb_indexing`](./src/indexing/mongodb_indexing) |
| Tipo e largura da chave | Chave estreita: mais chaves por página, árvore mais baixa | Trocar o tipo de uma chave que já existe | [`b_tree_vs_b_plus_tree`](./src/indexing/b_tree_vs_b_plus_tree) |
| Índice que não encolheu depois de apagar muito | No PostgreSQL, `REINDEX`; no InnoDB, `OPTIMIZE TABLE` | Rodar qualquer um dos dois fora de um banco de teste | [`b_tree_step_by_step`](./src/indexing/b_tree_step_by_step) |

**Performance**

| Situação | O que fazer | Pergunte ao desenvolvedor antes de | Tema |
| --- | --- | --- | --- |
| Query lenta | Rodar `EXPLAIN` antes de culpar "o banco lento", e ler o plano de baixo para cima | Criar índice covering por causa de um plano | [`explain`](./src/performance/explain) |
| `SELECT *` | Selecionar só o que a aplicação usa. `SELECT *` sem limite nem paginação: nunca em produção | — | [`explain`](./src/performance/explain), [`pool_vs_new_connection`](./src/connection_pooling/pool_vs_new_connection) |
| Chave primária de tabela que cresce | `bigint` | Trocar de `int` para `bigint` numa tabela que já existe | [`explain`](./src/performance/explain) |
| Contagem que não precisa ser exata | Usar a estimativa do banco em vez de `SELECT COUNT(*)` | Trocar uma contagem exata por estimativa | [`explain`](./src/performance/explain) |
| Medir uma query | `EXPLAIN ANALYZE`, com volume parecido com o real. Ele executa de verdade: no PostgreSQL, envolver a escrita em `BEGIN; ... ROLLBACK;` | Rodar `EXPLAIN ANALYZE` de uma escrita ou de uma query pesada num banco em uso; mudar `work_mem` ou outra configuração do banco | [`explain_analyze`](./src/performance/explain_analyze) |
| Paginar | Offset para listas e tabelas menores, quando ir à página N importa. Cursor para tabelas grandes, sabendo que ele só dá anterior e próximo | Escolher, quando a feature não diz se precisa de página N; trocar offset por cursor numa listagem que já existe | [`pagination`](./src/performance/pagination) |
| "Banco inchado" ou "índice que não funciona" no PostgreSQL | Olhar se o vacuum está passando e se alguém o está segurando. Autovacuum ligado em produção | Rodar `VACUUM FULL` numa tabela em uso; mudar parâmetro de autovacuum fora de um banco de teste | [`vacuum`](./src/performance/vacuum) |

**Connection pooling**

| Situação | O que fazer | Pergunte ao desenvolvedor antes de | Tema |
| --- | --- | --- | --- |
| Abrir conexões | Um pool criado na subida do servidor, não um por requisição. No MongoDB, um cliente para a aplicação inteira | Trocar a forma como uma aplicação que já está no ar abre conexões | [`pool_vs_new_connection`](./src/connection_pooling/pool_vs_new_connection) |
| Transação | A mesma conexão do início ao fim: pedir um cliente ao pool, executar as queries e liberar de volta num `finally`. No MongoDB, a mesma sessão em todas as operações. Esquecer o release é o vazamento clássico | Mudar no servidor o tempo limite de transação parada | [`pooled_transactions`](./src/connection_pooling/pooled_transactions) |
| Tamanho do pool | Mais conexão não é mais desempenho. Instâncias × `max` tem de caber no limite do banco com folga; tempo de espera finito; com muitas instâncias, pooler externo | Mudar `max_connections` no servidor; instalar um pooler externo; usar o modo `transaction` dele em aplicação que depende de estado de sessão | [`pool_sizing`](./src/connection_pooling/pool_sizing) |

**Cache**

| Situação | O que fazer | Pergunte ao desenvolvedor antes de | Tema |
| --- | --- | --- | --- |
| Pôr cache na frente de um dado | Não usar onde o dado muda o tempo todo e precisa ser exato (saldo, estoque no checkout). Cache não conserta query ruim | Decidir quanto dado velho o negócio tolera | [`cached_data`](./src/cached_data) |
| Gravar uma chave de cache | TTL curto para dado que muda e importa, longo para dado quase estático, e sempre algum TTL. A exceção medida é a chave do write-back que ainda não foi para o banco | Escolher o TTL: quanto dado velho se aceita, e por quanto tempo | [`cache_aside`](./src/cached_data/cache_aside) |
| Dado que não pode sumir | A confirmação espera a fonte: write-through ou escrita direto no banco. Write-back só onde perder a última escrita é tolerável | Usar write-back | [`write_through`](./src/cached_data/write_through), [`write_back`](./src/cached_data/write_back) |
| Chave quente que expira | Lock de recomputação, jitter no TTL ou refresh antecipado | Servir valor velho durante a recomputação | [`cache_stampede`](./src/cached_data/cache_stampede) |
| Busca repetida por chave que não existe | Cachear o "não existe", com TTL curto | Escolher o TTL do "não existe" | [`cache_stampede`](./src/cached_data/cache_stampede) |
| Cache cheio | No Redis, configurar a expulsão: ela não vem ligada (o padrão é `noeviction`) | Mudar `maxmemory` ou a política de expulsão de um Redis em uso | [`lru_eviction`](./src/cached_data/lru_eviction) |

Regra geral: **o que não estiver definido, de forma implícita ou explícita, na documentação da feature se pergunta ao desenvolvedor.**

---

## Linguagens e estrutura

```text
src/
├── race_conditions/
├── indexing/
├── performance/
│   └── <tema>/
│       ├── README.md
│       ├── postgresql/      .sql para PostgreSQL
│       ├── mysql/           .sql para MySQL (InnoDB)
│       └── mongodb/         .js para mongosh
├── connection_pooling/
│   └── <tema>/<banco>/{go,python,php,ts}/main.*
└── cached_data/
    └── <tema>/{go,python,php,ts}/main.*
tools/                       como rodar e conferir os exemplos
docker-compose.yml           os bancos descartáveis usados nos testes
```

A organização existe para **localizar o tema, o banco e a linguagem**, não para modelar a arquitetura de uma aplicação.

---

## Como executar os exemplos

Os bancos sobem em containers descartáveis, em portas fora do padrão para não colidir com o que já roda na máquina.

```bash
docker compose up -d --wait        # PostgreSQL 16 e 18, MySQL 8.4, MongoDB 8, Redis 7, Memcached 1.6

tools/run src/race_conditions/concurrency_control/postgresql/02_pessimistic_lock.sql
tools/verify src/race_conditions   # roda e confere todos os exemplos de um assunto
tools/verify                       # o repositório inteiro: 411 exemplos, cerca de 40 minutos (há cargas de 10 milhões de linhas)

docker compose down -v             # apaga tudo
```

| Tipo de exemplo | Como roda |
| --- | --- |
| `.sql` de uma sessão | `psql` ou `mysql` dentro do container |
| `.sql` com `-- @A`, `-- @B` | `tools/sessions.py` abre uma conexão por sessão, executa na ordem do arquivo e confere o resultado esperado |
| `.js` em `mongodb/` | `mongosh` dentro do container |
| `main.go`, `main.py`, `main.ts` | Na máquina, contra as portas do compose |
| `main.php` | No container `php`, que traz as extensões necessárias |

Os cenários de concorrência são arquivos `.sql` comuns: quem não quiser usar a ferramenta pode segui-los à mão, com um terminal por sessão.

O PostgreSQL 18 só é usado pelos poucos exemplos que mostram algo específico dele (skip scan, por exemplo); esses arquivos trazem a linha `-- servico: postgres18`.

Algumas provas exigem derrubar ou criar servidores (queda do banco, atraso de réplica, perda de escrita no cache, pooler externo). Elas ficam em roteiros de shell na pasta do tema, fora do `tools/verify`.

### Setup local (uma vez)

```bash
uv sync                                        # Python: tools/sessions.py e exemplos
npm install                                    # TypeScript
docker compose --profile php build php         # PHP com pdo_pgsql, pdo_mysql, mongodb, redis, memcached
docker compose --profile php run --rm php composer install
# Go: dependências declaradas em go.mod
```

Requisitos aproximados: Docker com Compose, [uv](https://docs.astral.sh/uv/) com Python ≥ 3.11, Node.js ≥ 20, Go ≥ 1.26. PHP não precisa estar instalado na máquina: roda no container.

Para rodar um exemplo Go fora do `tools/run`, use `GOFLAGS=-mod=readonly go run .` na pasta dele: a pasta `vendor/` do Composer na raiz faria o Go entrar em modo vendor.

O formato dos cenários de concorrência (os marcadores `-- @A` e as expectativas entre colchetes) está descrito no cabeçalho de [`tools/sessions.py`](./tools/sessions.py).

---

## Como agentes de IA devem usar este repositório

1. **Identificar a situação**: disputa por dado (race condition), consulta lenta (índice, plano), listagem (paginação), conexões (pool) ou leitura repetida (cache).
2. **Localizar o tema** nas tabelas acima e ler o `README.md` dele.
3. **Seguir a regra de conduta** do tema, nas quatro partes. O que estiver em "Quando pedir autorização ao desenvolvedor" se pergunta antes de implementar.
4. **Espelhar o exemplo do banco alvo** (`postgresql/`, `mysql/`, `mongodb/`) ou da linguagem alvo, adaptando os nomes do domínio. Conferir em "O que os exemplos provam" se o comportamento vale para o banco em uso.
5. **Provar antes de afirmar**: o ganho de um índice aparece no plano; a correção de uma corrida aparece com duas sessões. Não presumir.
6. **Não forçar a técnica**: se a situação não casa com o tema, não aplicar por hábito.

Critério de qualidade esperado: *um revisor humano reconhece a técnica, entende por que ela foi escolhida e consegue repetir a prova.*

---

## Princípios editoriais

- **Todo tema é um guia:** o que fazer, como fazer, quando fazer e quando pedir autorização ao desenvolvedor.
- **O texto do tema é o das notas do mantenedor**, com o sentido delas.
- **Onde as notas não batem com o experimento, vale o experimento.** Nenhum exemplo entra sem teste.
- **Regra de conduta não se remove.** Conhecimento se complementa.
- **Conceito não tem autor.** Os temas não atribuem conceito a autor de vídeo, curso ou artigo.
- Exemplos **pequenos**, com domínio neutro, cada um provando uma coisa só.
- Diferença entre bancos é conteúdo: não se força paridade onde ela não existe.

---

## Origem

Os textos são notas de estudo do mantenedor, reunidas de várias fontes de pesquisa e escritas em pt-BR. Os exemplos e as medições são do próprio repositório. Os temas de race conditions que vêm de uma síntese de artigos têm esses artigos listados em [`src/race_conditions`](./src/race_conditions).

---

## Licença

Na ausência de licença explícita, trate o conteúdo como material de estudo e confirme com o mantenedor antes de reutilizar em produto.
