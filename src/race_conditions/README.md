# Race conditions

O bug é sempre o mesmo: duas requisições leem o mesmo estado, tomam a mesma decisão e escrevem, e o sistema vende o que não tem. Este README é o guia do assunto: diz o que fazer em cada situação, qual dos 14 temas ensina como, e o que se pergunta ao desenvolvedor antes de fazer. Cada tema traz exemplos executados com sessões concorrentes de verdade em PostgreSQL, MySQL e MongoDB.

## Por onde começar

Ache a situação, faça o que a linha diz e leia o tema antes de escrever o código.

| Situação | O que fazer | Como: o tema |
| --- | --- | --- |
| Duas transações disputam a mesma linha | Lock pessimista, sempre: trave a linha antes de decidir. O otimista só entra se o desenvolvedor falar de forma explícita que pode | [`concurrency_control`](./concurrency_control) |
| Dois compradores, o último item (decrementar estoque, vaga, crédito) | Update atômico condicional: `UPDATE ... WHERE stock > 0` e olhe as linhas afetadas | [`last_item_problem`](./last_item_problem) |
| Ler, decidir e escrever na mesma linha | `SELECT ... FOR UPDATE` em transação curta | [`select_for_update`](./select_for_update) |
| Criar se não existir | Constraint única quando a regra é unicidade; advisory lock ou serialização explícita quando não é | [`check_for_absence`](./check_for_absence), [`unique_key_concurrency`](./unique_key_concurrency) |
| Fila de jobs, vários workers | `FOR UPDATE SKIP LOCKED`: ninguém espera, cada worker pega um job | [`select_for_update`](./select_for_update) |
| Rodar uma vez só (relatório do dia, processo singleton) | Advisory lock com chave lógica | [`advisory_locks`](./advisory_locks) |
| Contador, ou inserir-ou-atualizar | Upsert atômico, sem leitura prévia | [`atomic_upsert`](./atomic_upsert) |
| A mesma operação pode chegar duas vezes | Constraint `UNIQUE` + "não faça nada", deixando o banco arbitrar | [`atomic_upsert`](./atomic_upsert) |
| A transação pega mais de um lock | Trave sempre em ordem consistente e deixe a aplicação pronta para retry da transação | [`deadlocks`](./deadlocks) |
| Regra complexa demais para lock manual | `SERIALIZABLE`, com a aplicação repetindo a transação inteira: retry não é opcional nesse desenho. Se o nível de isolamento não está descrito na feature, pergunte antes | [`serializable`](./serializable), [`check_for_absence`](./check_for_absence) |
| A transação movimenta itens no estoque, cargas, dinheiro, documentos fiscais e contábeis | Tudo ou nada: todas as queries devem ter sucesso, e caso uma falhe, a transação deve fazer rollback | [`atomicity`](./atomicity) |
| Demais tipos de dados, gravados em lote | A falha de um não mata o lote: falhe o item com mais de 3 tentativas em erro, armazene o log, continue para o próximo e responda ao final quantos no lote, quantos sucessos, quantas falhas e o log de cada falha | [`atomicity`](./atomicity) |
| A feature não deixa explícito o nível de atomicidade | Pergunte ao desenvolvedor | [`atomicity`](./atomicity) |
| O nível de isolamento não está descrito | Pergunte ao desenvolvedor. O nível pode ser definido por transação, sem trocar o padrão do banco | [`isolation`](./isolation) |
| A transação decide com base no que leu, em `REPEATABLE READ` | Obrigue primeiro o lock da linha, ou mesmo da tabela, antes de executar | [`repeatable_read`](./repeatable_read) |
| A leitura precisa ver na hora o que acabou de ser commitado? | SIM para as métricas do core do produto, dinheiro, fiscal e contábil, e quando há um banco só. Com lead/follower, provavelmente NÃO: garanta um schema stale/fresh eficiente | [`consistency`](./consistency) |
| Onde guardar o que foi commitado | Em banco durável e não volátil. Redis, Memcached, storage e cookies do browser não podem executar e armazenar transações: são para cachear leitura | [`durability`](./durability) |

## Regra de conduta

As regras dos temas, com as palavras de cada um. O texto completo está no tema.

### O que é padrão

- **Lock pessimista** ([`concurrency_control`](./concurrency_control)): O padrão da nossa forma de controle de concorrência vai ser sempre o lock pessimista. Congestão crônica de escrita é falha no schema/modelo/desenho do banco, não é a troca do lock que vai resolver.
- **Tudo ou nada** ([`atomicity`](./atomicity)): Todas as queries em uma transação (tx) devem ter sucesso, e caso uma falhe, a transação deve fazer rollback. No MySQL esse rollback é da aplicação: o erro desfaz só o comando que falhou. Isso se aplica principalmente em transações que envolvem movimentação de itens no estoque, cargas, dinheiro e documentos fiscais e contábeis.
- **Lotes** ([`atomicity`](./atomicity)): Demais tipos de dados sendo transacionados podem ser feitos em lotes, onde nem sempre queremos que a falha de um mate o lote todo. Quando isso acontecer, ele deve falhar imediatamente o item com mais de 3 tentativas em erro, armazenar o log desse erro e continuar para o próximo item do batch, respondendo ao final quantos no lote, quantos sucessos, quantas falhas e o log de cada falha.
- **Isolamento** ([`isolation`](./isolation)): Antipadrão a ser evitado: falta de isolamento, ou nível de isolamento incorreto, causa os "Read Phenomena". Os níveis de isolamento definem a forma de combater esses erros antipadrão de leitura/escrita e podem ser manipulados a nível de transação, e não necessariamente obrigam a trocar o padrão de isolamento do banco. Observação importante a ser levada em conta: isolamento é inversamente proporcional a performance, embora possa ser mitigado por índices, b-tree, memória e CPU. Níveis mais altos de isolamento vão criar transações mais caras invariavelmente.
- **Consistência em dados** ([`consistency`](./consistency)): Existem dois tipos de consistência que precisam ser igualmente tratados como importantes no banco de dados. Métricas muito importantes, como estoque, produtos, dinheiro, impostos, documentos contábeis e demais métricas intrínsecas ao core do produto, por default exigem consistência de dados.
- **Consistência em leitura** ([`consistency`](./consistency)): Se uma tx commitar uma mudança, a tx atual precisa ver isso imediatamente? Se você está lidando com as métricas de mais importância do core do produto ou relativas a dinheiro, fiscal e contábil, SIM. Se temos somente um banco de dados, SIM. Se temos múltiplos bancos de dados num schema lead/follower ou em múltiplos servidores horizontais, provavelmente NÃO. É sabido que não é possível garantir consistência de leitura em múltiplos bancos horizontais com dados particionados, e isso é ok: o trabalho é garantir um schema stale/fresh eficiente e tão atualizado e consistente quanto possível, sem impactar a performance dessa tx.
- **Durabilidade** ([`durability`](./durability)): Transações commitadas precisam ser persistidas em um banco de dados durável e não volátil. Redis, Memcached, storage, cookies do browser não podem executar e armazenar transações. Eles são usados para cachear leitura, e principalmente leitura, delegando ao banco quando seus dados estão stale além do TTL permitido. Dados que podem ser cacheados devem ser cacheados de forma eficiente, sem que isso implique necessariamente em txs novas no banco (cookies de preferência e mapa de navegação são um bom exemplo).
- **Repeatable read** ([`repeatable_read`](./repeatable_read)): Uma tx real precisaria obrigar primeiro o lock da linha ou mesmo da tabela antes de executar: o da tabela no PostgreSQL, o da linha no MySQL, um documento de guarda no MongoDB.

### Quando pedir autorização ao desenvolvedor

- **Antes de usar lock otimista** ([`concurrency_control`](./concurrency_control)): o padrão vai ser sempre o lock pessimista, a menos que o desenvolvedor fale de forma explícita que pode usar o otimista.
- **Quando o nível de atomicidade não está explícito** ([`atomicity`](./atomicity)): Quando uma feature não deixa esse tipo de importância explícito, o agente deve perguntar ao desenvolvedor qual nível de atomicidade ele precisa nessa query.
- **Quando o nível de isolamento não está descrito** ([`isolation`](./isolation)): Quando não houver descrito de forma implícita ou explícita qual nível de isolamento usar, o ideal é perguntar ao desenvolvedor sobre o isolamento naquela transação, tabela ou banco.
- **Antes de usar `READ UNCOMMITTED`** ([`isolation`](./isolation)): Read uncommitted: nenhum nível de isolamento, só vale para queries e otimizações muito específicas. Pergunte antes de usar essa.
- **Antes de trocar consistência por velocidade** ([`consistency`](./consistency)): Como consistência em dados torna-se uma regra de negócio, vale a pena perguntar ao usuário se ele precisa disso em métricas menos importantes, onde podemos entregar dados menos consistentes em troca de velocidade.
- **No que nenhum tema define:** o que não estiver definido, de forma implícita ou explícita, na documentação da feature se pergunta ao desenvolvedor.

## Temas e intenções

Fundamentos (o que uma transação garante):

- **[Atomicidade](./atomicity)** - Fazer um conjunto de escritas valer inteiro ou não valer nada, e decidir, para cada tipo de dado, se a falha de uma parte deve derrubar o todo.
- **[Consistência](./consistency)** - Garantir que o banco só guarde estados que a regra de negócio aceita e decidir, para cada leitura, se ela precisa enxergar na hora o que acabou de ser commitado.
- **[Isolamento](./isolation)** - Decidir o que uma transação pode enxergar do trabalho das outras: os níveis de isolamento e os erros de leitura e de escrita que cada um evita.
- **[Durabilidade](./durability)** - Garantir que uma transação confirmada continue existindo depois de uma queda, e não entregar essa responsabilidade a um armazenamento que não a assume.
- **[Repeatable read](./repeatable_read)** - Mostrar o que duas transações em `REPEATABLE READ` enxergam uma da outra e por que uma transação real precisa travar a linha, ou a tabela, antes de executar.
- **[Serializable](./serializable)** - Forçar que as transações ocorram uma somente após a outra: o nível de isolamento mais alto e o menos performático.

Estratégias (como decidir uma disputa):

- **[Controle de concorrência](./concurrency_control)** - Decidir quem fica com uma linha disputada: travar antes de decidir (pessimista) ou conferir na hora de gravar (otimista). Traz a regra de conduta central do assunto.
- **[Chave única e concorrência](./unique_key_concurrency)** - Usar a chave primária ou única como árbitro entre requisições concorrentes: o banco entrega um vencedor e, para os outros, um erro tratável.

Problemas e ferramentas (os formatos do mapa). Primeiro as correções clássicas (lock pessimista, update atômico, lock otimista), depois onde elas falham, num caso real de checkout, e por fim uma ferramenta para cada padrão:

- **[O problema do último item](./last_item_problem)** - Vender o último item uma vez só: o bug check-then-act, três correções, três filosofias, e por que isolamento não é lock.
- **[SELECT ... FOR UPDATE](./select_for_update)** - Travar a linha na leitura: o segundo espera, relê e decide certo; `NOWAIT`, `SKIP LOCKED` e fila de jobs.
- **[Verificar ausência antes de criar](./check_for_absence)** - Proteger a inexistência de um registro, quando não há linha para travar.
- **[Deadlocks](./deadlocks)** - O problema que o lock cria: ordem de lock consistente e retry como parte do desenho.
- **[Advisory locks](./advisory_locks)** - Coordenação que não é sobre uma linha: lock por chave lógica, de transação ou de sessão.
- **[Upsert atômico](./atomic_upsert)** - Inserir ou atualizar num comando só, sem leitura prévia: contador e prevenção de duplicidade.

## O mapa que fica

Oito formatos de problema, a ferramenta de cada um em SQL e em MongoDB, e o tema que ensina. Cada linha foi executada nos exemplos do tema indicado.

| Padrão do problema | SQL | MongoDB | Tema |
| --- | --- | --- | --- |
| Decrementar recurso (estoque, vaga, crédito) | `UPDATE ... WHERE stock > 0` + linhas afetadas | `findOneAndUpdate({stock: {$gt: 0}}, {$inc: {stock: -1}})` | [`last_item_problem`](./last_item_problem) |
| Ler, decidir e escrever na mesma linha | `SELECT ... FOR UPDATE` em transação curta | update condicional; transação se forem vários docs | [`select_for_update`](./select_for_update), [`concurrency_control`](./concurrency_control) |
| Criar se não existir / unicidade | constraint `UNIQUE` (+ tratar `23505` no PostgreSQL, `1062` no MySQL) | índice único (+ tratar `11000`) | [`check_for_absence`](./check_for_absence), [`unique_key_concurrency`](./unique_key_concurrency) |
| Fila de jobs, vários workers | `FOR UPDATE SKIP LOCKED` | claim atômico mudando status no filtro | [`select_for_update`](./select_for_update) |
| Coordenação sem linha (singleton, relatório) | `pg_advisory_xact_lock(chave)` no PostgreSQL, `GET_LOCK(nome, timeout)` no MySQL | documento de lock com lease; lock ocupado chega como erro `11000` | [`advisory_locks`](./advisory_locks) |
| Regra complexa, conflito detectável depois | `SERIALIZABLE` + retry: em `40001` no PostgreSQL; no MySQL o nível trava em vez de detectar, e o retry é no deadlock `1213` | transação + retry de erro transitório, que só vem quando as transações escrevem no mesmo documento | [`check_for_absence`](./check_for_absence), [`serializable`](./serializable) |
| Conflito raro (edição) | coluna `version` no `WHERE` | `version` no filtro do update | [`concurrency_control`](./concurrency_control), [`last_item_problem`](./last_item_problem) |
| Contador / upsert | `INSERT ... ON CONFLICT DO UPDATE` no PostgreSQL, `INSERT ... ON DUPLICATE KEY UPDATE` no MySQL | `updateOne(..., {upsert: true})` com `$inc` e índice único nos campos do filtro | [`atomic_upsert`](./atomic_upsert) |

O que a tabela diz de cada banco vem destes exemplos: chave duplicada no MySQL ([`04_unique_constraint.sql`](./check_for_absence/mysql/04_unique_constraint.sql)), `GET_LOCK` ([`01_get_lock.sql`](./advisory_locks/mysql/01_get_lock.sql)), lease ocupado ([`01_lease_lock.js`](./advisory_locks/mongodb/01_lease_lock.js)), `SERIALIZABLE` no PostgreSQL e no MySQL ([`06_serializable_retry.sql`](./check_for_absence/postgresql/06_serializable_retry.sql), [`06_serializable_is_locking.sql`](./check_for_absence/mysql/06_serializable_is_locking.sql)), transação do MongoDB que não detecta ([`02_transaction_does_not_detect.js`](./check_for_absence/mongodb/02_transaction_does_not_detect.js)), upsert no MySQL e no MongoDB ([`02_on_duplicate_key_update.sql`](./atomic_upsert/mysql/02_on_duplicate_key_update.sql), [`03_upsert_needs_unique_index.js`](./atomic_upsert/mongodb/03_upsert_needs_unique_index.js)).

### O fio condutor

Race condition nasce quando uma decisão depende de um valor que pode mudar entre a leitura e a escrita. Todas as soluções fazem uma de três coisas:

```mermaid
flowchart TD
    R[A decisão depende de um valor<br/>que pode mudar entre ler e escrever] --> S[Serializar quem decide<br/>um de cada vez]
    R --> F[Fundir verificação e escrita<br/>uma operação atômica só]
    R --> D[Detectar e repetir<br/>o conflito vira erro esperado]
    S --> S1[SELECT ... FOR UPDATE<br/>advisory lock<br/>mutex distribuído]
    F --> F1[update condicional<br/>upsert ON CONFLICT<br/>constraint UNIQUE]
    D --> D1[versão otimista<br/>SERIALIZABLE + retry<br/>deadlock + retry]
```

- Serializar quem decide: lock ou mutex.
- Fundir verificação e escrita numa operação atômica: update condicional, upsert, constraint.
- Detectar o conflito e repetir: versão otimista, `SERIALIZABLE`, deadlock com retry.

**A lição.** Transação e nível de isolamento, sozinhos, não fazem nenhuma das três pela sua decisão.

**A pergunta certa.** Não é "qual nível de isolamento uso?", e sim: "o que acontece se duas transações executarem exatamente estas instruções ao mesmo tempo?"

### Casar a ferramenta com o padrão de contenção

Não existe "a" solução; existe a ferramenta certa para cada forma de disputa. São seis soluções no PostgreSQL: `FOR UPDATE`, `SKIP LOCKED` para fila, advisory locks, `SERIALIZABLE` com retry, lock otimista com versão e upsert atômico com `ON CONFLICT`. Mais a prevenção de duplicidade com constraint única. Os equivalentes no MySQL e no MongoDB estão no mapa acima.

| Quando | Use |
| --- | --- |
| Precisa ler, decidir e escrever na mesma linha, e pode esperar | `SELECT ... FOR UPDATE` |
| Fila de jobs, qualquer linha serve | `FOR UPDATE SKIP LOCKED`: ninguém espera, cada worker pega um job |
| Coordenação que não é sobre uma linha (gerar o relatório do dia uma vez, processo singleton) | Advisory lock com chave lógica. A versão `pg_advisory_xact_lock` libera sozinha no commit, e travar sempre em ordem consistente evita deadlock |
| Regra complexa demais para lock manual | `SERIALIZABLE`: o banco detecta a anomalia e aborta com SQLSTATE `40001`. O preço é a aplicação repetir a transação inteira; retry não é opcional nesse desenho |
| Conflito raro (edição de documento) | Versão otimista: o update só passa se a versão for a esperada; zero linhas = conflito |
| Contador ou upsert | `INSERT ... ON CONFLICT DO UPDATE` atômico, sem leitura prévia e sem janela de corrida |
| Duplicidade | Constraint `UNIQUE` + `ON CONFLICT DO NOTHING`, deixando o banco arbitrar |

> Regra de conduta de [`concurrency_control`](./concurrency_control), para a linha da versão otimista: o padrão vai ser sempre o lock pessimista, a menos que o desenvolvedor fale de forma explícita que pode usar o otimista.

**Frase de entrevista.** "Eu escolho pela forma da contenção: update condicional para decremento, `FOR UPDATE` para ler-decidir-escrever, `SKIP LOCKED` para fila, advisory lock para coordenação sem linha, `SERIALIZABLE` com retry quando a regra é complexa, e constraint única quando a regra é unicidade."

---

## O que os exemplos provam

Complemento ao mapa acima: os códigos de erro que a aplicação precisa conhecer, medidos nos exemplos dos temas em PostgreSQL 16, MySQL 8.4 e MongoDB 8. No PostgreSQL o código é o SQLSTATE; no MySQL, o número do erro; no MongoDB, o `code`.

| Situação | PostgreSQL 16 | MySQL 8.4 | MongoDB 8 | O que fazer |
| --- | --- | --- | --- | --- |
| Chave duplicada | `23505` | `1062` | `11000` | Responder "já existe" (409) |
| Lock ocupado com `NOWAIT` | `55P03` | `3572` | — | Responder "ocupado" ou tentar depois |
| Tempo de espera por lock esgotado | `55P03` | `1205` | — | `ROLLBACK` e repetir, ou responder "ocupado" |
| Deadlock | `40P01` | `1213` (`3058` entre `GET_LOCK`) | — | Repetir a transação inteira |
| Conflito detectado pelo banco | `40001` | `1213` (em `SERIALIZABLE`) | `112` (`WriteConflict`) | Repetir a transação inteira |
| Valor recusado por `CHECK` / validator | `23514` | `3819` | `121` | Tratar como regra violada |
| Comando em transação já abortada | `25P02` | não existe: o erro desfaz só o comando (deadlock desfaz a transação) | `251` no commit | `ROLLBACK` antes de qualquer coisa |

```bash
tools/verify src/race_conditions      # todos os exemplos do assunto, com conferência
```

## Roteiros que mexem em containers

Dois temas têm um roteiro de shell além dos exemplos, porque a prova exige derrubar ou criar servidores. Eles não entram no `tools/verify` e a saída real está colada no README de cada tema.

- [`durability/crash_test.sh`](./durability/crash_test.sh) mata com `SIGKILL` os bancos e caches do laboratório e confere o que sobreviveu. Derruba os containers do `docker-compose.yml` em uso: rode só no laboratório.
- [`consistency/replica_lag.sh`](./consistency/replica_lag.sh) sobe um líder e um seguidor PostgreSQL em containers próprios, mede o atraso de réplica e remove tudo no fim.

## Fontes da síntese

Os seis temas de "problemas e ferramentas" partem de uma síntese de estudo de cinco artigos sobre race conditions em banco de dados. É uma síntese livre, em pt-BR, não afiliada aos autores; os direitos dos textos originais pertencem a eles.

| # | Artigo | Publicado em |
| --- | --- | --- |
| 1 | [What happens when two users buy the last item at the same time?](https://dev.to/alistair007/what-happens-when-two-users-buy-the-last-item-at-the-same-time-3jjh) | dev.to |
| 2 | [MySQL race conditions: fixing the last item problem](https://hackernoon.com/mysql-race-conditions-fixing-the-last-item-problem) | HackerNoon |
| 3 | [Preventing race conditions with SELECT FOR UPDATE in web applications](https://leapcell.io/blog/preventing-race-conditions-with-select-for-update-in-web-applications) | Leapcell |
| 4 | [No one should have to learn about transaction isolation levels](https://dev.to/cainlevy/no-one-should-have-to-learn-about-transaction-isolation-levels-2jal) | dev.to (relato) |
| 5 | [How to handle race conditions in PostgreSQL functions](https://oneuptime.com/blog/post/2026-01-25-postgresql-race-conditions/markdown) | OneUptime |
