# Isolamento — Race conditions

## Intenção

*Decidir o que uma transação pode enxergar do trabalho das outras enquanto todas rodam ao mesmo tempo, sabendo quais erros de leitura e de escrita cada nível de isolamento evita em cada banco.*

---

## Regra de conduta

### O que fazer

- Evite o antipadrão: falta de isolamento, ou nível de isolamento incorreto, causa os "Read Phenomena" (dirty read, non-repeatable read, phantom read e lost update).
- Escolha o nível por transação: os níveis de isolamento podem ser manipulados a nível de transação e não obrigam a trocar o padrão de isolamento do banco.
- Confira o padrão do banco em uso em vez de presumir: é `read committed` no PostgreSQL e `REPEATABLE-READ` no MySQL (InnoDB), e o MongoDB não tem os níveis SQL ([`postgresql/06_level_per_transaction.sql`](./postgresql/06_level_per_transaction.sql), [`mysql/06_level_per_transaction.sql`](./mysql/06_level_per_transaction.sql)).
- Em repeatable read, dê um lock antes da escrita que depende do que foi lido. Usar sem lock pode resultar em falha de consistência futura no banco: write skew nos dois bancos e, no MySQL, lost update ([`postgresql/05_write_skew.sql`](./postgresql/05_write_skew.sql), [`mysql/04_lost_update.sql`](./mysql/04_lost_update.sql)).
- Leve em conta que isolamento é inversamente proporcional a performance, embora possa ser mitigado por índices, b-tree, memória e CPU. Níveis mais altos de isolamento vão criar transações mais caras invariavelmente.

### Como fazer

- **Pedir o nível só para uma transação.** No PostgreSQL, `BEGIN ISOLATION LEVEL ...` ou `SET TRANSACTION` como primeiro comando; no MySQL, `SET TRANSACTION ISOLATION LEVEL ...` antes de `START TRANSACTION`, que vale para a transação seguinte. No MongoDB, `readConcern` na operação ou em `startTransaction`.
- **Evitar o lost update sem subir o nível.** Faça a conta dentro da escrita (`SET balance = balance + 10`; `$inc` no MongoDB): os 20 depósitos simultâneos terminaram em 300 nos dois bancos SQL ([`postgresql/04_lost_update.sql`](./postgresql/04_lost_update.sql), [`mysql/04_lost_update.sql`](./mysql/04_lost_update.sql), [`mongodb/03_lost_update.js`](./mongodb/03_lost_update.js)).
- **Travar o que foi lido.** No MySQL, com `SELECT ... FOR UPDATE` na faixa, o `INSERT` da outra transação fica esperando e a escrita encontra as mesmas linhas que leu ([`mysql/03_phantom_read.sql`](./mysql/03_phantom_read.sql)). O lock de linha está em [`select_for_update`](../select_for_update).
- **Tratar o erro do nível mais alto.** Repita a transação inteira quando o banco abortar: `40001` no PostgreSQL (repeatable read e serializable), deadlock `1213` no MySQL (serializable) e `WriteConflict` (112) na transação do MongoDB ([`postgresql/04_lost_update.sql`](./postgresql/04_lost_update.sql), [`mysql/05_write_skew.sql`](./mysql/05_write_skew.sql), [`mongodb/03_lost_update.js`](./mongodb/03_lost_update.js)).
- **Write skew no MongoDB.** Não há nível mais alto para pedir: faça as transações que dependem do mesmo conjunto escreverem num mesmo documento, para que o conflito exista ([`mongodb/04_write_skew.js`](./mongodb/04_write_skew.js)).

O nível pedido para uma transação no PostgreSQL, de [`postgresql/06_level_per_transaction.sql`](./postgresql/06_level_per_transaction.sql):

```sql
-- @A [valor repeatable read]  o nível pedido no BEGIN vale para esta transação
BEGIN ISOLATION LEVEL REPEATABLE READ;
SHOW transaction_isolation;
```

No MySQL, de [`mysql/06_level_per_transaction.sql`](./mysql/06_level_per_transaction.sql):

```sql
-- @A [valor READ COMMITTED]  o nível pedido com SET TRANSACTION vale para a transação seguinte
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
START TRANSACTION;
SELECT isolation_level FROM performance_schema.events_transactions_current
WHERE thread_id = PS_CURRENT_THREAD_ID();
```

No MongoDB, de [`mongodb/05_read_concern.js`](./mongodb/05_read_concern.js):

```js
const session = db.getMongo().startSession();
const wallets = session.getDatabase(db.getName()).wallets;
session.startTransaction({ readConcern: { level: "snapshot" }, writeConcern: { w: "majority" } });
```

### Quando fazer

- **Read committed:** costuma ser o minimamente bom para o banco: cada query ou tx lê somente valores já commitados. Deixa passar non-repeatable read, phantom read e lost update nos dois bancos SQL (exemplos `02`, `03` e `04`).
- **Repeatable read:** quando se precisa de consistência de dados, sem ser afetado por transações novas. Evita o lost update no PostgreSQL (com `40001`) e não no MySQL, e não evita o write skew em nenhum dos dois (exemplos `04` e `05`).
- **Serializable:** quando se precisa do padrão mais consistente para escrita e leitura, sabendo que é o mais lento. Nele o write skew não aconteceu em nenhum dos dois bancos ([`postgresql/05_write_skew.sql`](./postgresql/05_write_skew.sql), [`mysql/05_write_skew.sql`](./mysql/05_write_skew.sql)).
- **Read uncommitted:** só para queries e otimizações muito específicas, e depois de perguntar. No MySQL a transação lê o que as outras ainda não commitaram; no PostgreSQL o nível é aceito e lê só o que foi commitado ([`mysql/01_dirty_read.sql`](./mysql/01_dirty_read.sql), [`postgresql/01_dirty_read.sql`](./postgresql/01_dirty_read.sql)).

### Quando pedir autorização ao desenvolvedor

- Read uncommitted só vale para queries e otimizações muito específicas: pergunte antes de usar essa.
- Quando não houver descrito de forma implícita ou explícita qual nível de isolamento usar, pergunte ao desenvolvedor sobre o isolamento naquela transação, tabela ou banco.
- Antes de trocar o nível de isolamento padrão do banco ou da sessão: o nível se pede por transação.
- No que este tema não define, vale a regra geral do repositório: o que não estiver definido, de forma implícita ou explícita, na documentação da feature se pergunta ao desenvolvedor.

---

## Sobre o isolamento

### Antipadrão a ser evitado

Falta de isolamento, ou nível de isolamento incorreto, causa os "Read Phenomena":

- **Dirty reads** (menos comum, só acontece quando a transação pede read uncommitted): ocorre quando uma tx não finalizada (commit/rollback) consegue ler a mudança feita por outra transação ainda não finalizada. Nenhum dos dois bancos SQL tem esse nível como default: no MySQL a leitura suja acontece, e no PostgreSQL o nível é aceito mas lê só o que foi commitado ([`mysql/01_dirty_read.sql`](./mysql/01_dirty_read.sql), [`postgresql/01_dirty_read.sql`](./postgresql/01_dirty_read.sql)).
- **Non-repeatable reads** (ocorre principalmente em bancos default em read committed, mais comum): faz uma transação e lê um valor, faz exatamente a mesma transação e lê-se um valor diferente, dada uma segunda tx que ocorreu e finalizou antes de finalizarmos a nossa transação.
- **Phantom read** (pouco comum, vai ocorrer em read committed e, no MySQL, também em repeatable read): ocorre quando você faz uma transação selecionando um lote de linhas/colunas e uma segunda transação insere/remove uma nova linha/coluna e commita, fazendo com que você receba um valor inconsistente com o primeiro lote puxado. Em repeatable read não ocorre no PostgreSQL; no MySQL ocorre quando a própria transação escreve na faixa: o `UPDATE` alcança a linha nova e o `SELECT` seguinte passa a contá-la ([`postgresql/03_phantom_read.sql`](./postgresql/03_phantom_read.sql), [`mysql/03_phantom_read.sql`](./mysql/03_phantom_read.sql)).
- **Lost updates**: nome explicativo, mas pode complementar o conceito do antipadrão aqui.

  > Complemento, medido em [`postgresql/04_lost_update.sql`](./postgresql/04_lost_update.sql), [`mysql/04_lost_update.sql`](./mysql/04_lost_update.sql) e [`mongodb/03_lost_update.js`](./mongodb/03_lost_update.js): duas transações leem o mesmo valor, cada uma calcula o valor novo na aplicação e as duas gravam; a segunda escrita foi calculada sem a primeira e a sobrescreve, sem erro para nenhuma das duas. 20 depósitos simultâneos de 10 numa carteira com saldo 100 terminaram com saldo 110, em vez de 300: no PostgreSQL e no MySQL em `READ COMMITTED`, com os 20 respondendo "ok", e no MongoDB fora de transação.

### Níveis de isolamento

Os níveis de isolamento definem a forma de combater esses erros antipadrão de leitura/escrita e podem ser manipulados a nível de transação, e não necessariamente obrigam a trocar o padrão de isolamento do banco.

- **Read uncommitted**: nenhum nível de isolamento, só vale para queries e otimizações muito específicas. Pergunte antes de usar essa.
- **Read committed**: padrão do PostgreSQL; o do MySQL (InnoDB) é repeatable read, e o MongoDB não tem os níveis SQL ([`postgresql/06_level_per_transaction.sql`](./postgresql/06_level_per_transaction.sql), [`mysql/06_level_per_transaction.sql`](./mysql/06_level_per_transaction.sql), [`mongodb/05_read_concern.js`](./mongodb/05_read_concern.js)). Costuma ser o minimamente bom para o banco. Cada query ou tx lê somente valores já commitados.
- **Repeatable read**: padrão mais usado quando se precisa de consistência de dados, sem ser afetado por transações novas de antes da tx iniciar. Cada transação só vai ler/ver o que já existia no banco até o momento do início da tx: a leitura vem de um snapshot, sem lock ([`postgresql/07_snapshot_without_locks.sql`](./postgresql/07_snapshot_without_locks.sql), [`mysql/07_snapshot_without_locks.sql`](./mysql/07_snapshot_without_locks.sql)). A escrita que depende do que foi lido é que só pode ser feita dando um lock na tabela/linha/coluna que está sendo transacionada; usar sem lock pode resultar em falha de consistência futura no banco: write skew nos dois bancos ([`postgresql/05_write_skew.sql`](./postgresql/05_write_skew.sql), [`mysql/05_write_skew.sql`](./mysql/05_write_skew.sql)) e, no MySQL, lost update ([`mysql/04_lost_update.sql`](./mysql/04_lost_update.sql)).
- **Serializable**: o resultado é o de tx síncrona, sem paralelismo, e é o padrão mais consistente para escrita e leitura que existe, além de ser o mais atômico e o mais isolado e, por consequência, o mais lento. Cada banco chega a esse resultado de um jeito: o PostgreSQL deixa as transações rodarem sem espera e recusa com `40001` o `COMMIT` da que quebraria a ordem; no MySQL a leitura deixa lock nas linhas, as escritas se esperam e uma é abortada com deadlock `1213` ([`postgresql/05_write_skew.sql`](./postgresql/05_write_skew.sql), [`mysql/05_write_skew.sql`](./mysql/05_write_skew.sql)).

**Observação importante a ser levada em conta:** isolamento é inversamente proporcional a performance, embora possa ser mitigado por índices, b-tree, memória e CPU. Níveis mais altos de isolamento vão criar transações mais caras invariavelmente.

> Complemento, medido em [`postgresql/04_lost_update.sql`](./postgresql/04_lost_update.sql) e [`mysql/04_lost_update.sql`](./mysql/04_lost_update.sql): o custo apareceu como trabalho refeito. De 20 depósitos simultâneos, 18 foram abortados com `40001` em repeatable read no PostgreSQL e 19 com deadlock `1213` em serializable no MySQL.

Quando não houver descrito de forma implícita ou explícita qual nível de isolamento usar, o ideal é perguntar ao desenvolvedor sobre o isolamento naquela transação, tabela ou banco.

---

## O que os exemplos provam

Complemento ao texto acima. Cada exemplo tenta reproduzir um fenômeno com duas sessões intercaladas, nível por nível, e confere se ele aconteceu. No lost update a disputa é repetida com 20 conexões.

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 |
| --- | --- | --- | --- |
| Padrão do banco | `read committed` | `REPEATABLE-READ` | Read concern `local`; não há níveis de isolamento SQL |
| Mudar só uma transação | `BEGIN ISOLATION LEVEL ...` ou `SET TRANSACTION` como primeiro comando | `SET TRANSACTION ISOLATION LEVEL ...` antes de `START TRANSACTION` (vale para uma transação) | `readConcern` na operação ou em `startTransaction` |
| Dirty read | Não acontece em `READ UNCOMMITTED`, `READ COMMITTED` nem `REPEATABLE READ`: o nível `READ UNCOMMITTED` é aceito, mas lê só o que foi commitado | Acontece em `READ UNCOMMITTED`. Não acontece em `READ COMMITTED` nem em `REPEATABLE READ`; em `SERIALIZABLE` a leitura espera a transação que escreveu | Não acontece, nem com read concern `local` |
| Non-repeatable read | Acontece em `READ COMMITTED`. Não acontece em `REPEATABLE READ` | Acontece em `READ COMMITTED`. Não acontece em `REPEATABLE READ` | Acontece fora de transação. Não acontece dentro |
| Phantom read | Acontece em `READ COMMITTED`. Em `REPEATABLE READ` não acontece, nem com escrita na faixa: o `UPDATE` altera as 3 linhas do snapshot e ignora a quarta | Acontece em `READ COMMITTED`. Em `REPEATABLE READ` não acontece só com `SELECT`; com escrita na faixa acontece: o `UPDATE` altera 4 linhas e o `SELECT` seguinte passa a contar 4. Com `SELECT ... FOR UPDATE` na faixa, o `INSERT` da outra transação fica esperando | Acontece fora de transação. Dentro não acontece, nem com escrita na faixa |
| Lost update: 20 depósitos de 10 sobre um saldo de 100 | `READ COMMITTED`: 20 "ok", saldo final 110. `REPEATABLE READ`: 2 commitaram, 18 × `40001`; o saldo bate com os depósitos commitados | `READ COMMITTED` e `REPEATABLE READ`: 20 "ok", saldo final 110. `SERIALIZABLE`: 1 commitou, 19 × `1213`; o saldo bate com os depósitos commitados | Fora de transação: saldo final 110. Em transação: quem grava depois recebe `WriteConflict` (112); com retry, saldo final 300, em 154 tentativas numa execução |
| O mesmo depósito com a conta dentro da escrita | `SET balance = balance + 10`: 20 "ok", saldo final 300 | `SET balance = balance + 10`: 20 "ok", saldo final 300 | `$inc`, sem transação |
| Write skew (duas transações leem o mesmo conjunto, cada uma grava numa linha diferente e juntas quebram uma regra) | Acontece em `REPEATABLE READ`. Em `SERIALIZABLE` não: `40001` no `COMMIT` | Acontece em `REPEATABLE READ`. Em `SERIALIZABLE` não: deadlock `1213` | Acontece dentro de transação, e não há nível mais alto para pedir |
| Como a leitura repetível é feita | Snapshot (MVCC), sem lock de linha | Snapshot (MVCC) para `SELECT` comum, sem lock | Snapshot dentro de transação |

Os números de commits e de erros variam a cada execução; o saldo final de 110 foi o resultado de uma execução. No MongoDB, operações soltas se comportaram como `READ COMMITTED` e a transação como o `REPEATABLE READ` do PostgreSQL, com `WriteConflict` (112) no lugar do `40001`.

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| Dirty read | Quem lê o que não foi commitado | [`01_dirty_read.sql`](./postgresql/01_dirty_read.sql) | [`01_dirty_read.sql`](./mysql/01_dirty_read.sql) | [`01_no_dirty_read.js`](./mongodb/01_no_dirty_read.js) |
| Non-repeatable read | A mesma leitura devolve valores diferentes | [`02_non_repeatable_read.sql`](./postgresql/02_non_repeatable_read.sql) | [`02_non_repeatable_read.sql`](./mysql/02_non_repeatable_read.sql) | [`02_snapshot_in_transaction.js`](./mongodb/02_snapshot_in_transaction.js) |
| Phantom read | A mesma seleção devolve conjuntos diferentes | [`03_phantom_read.sql`](./postgresql/03_phantom_read.sql) | [`03_phantom_read.sql`](./mysql/03_phantom_read.sql) | (mesmo arquivo `02`) |
| Lost update | Duas escritas calculadas sobre o mesmo valor | [`04_lost_update.sql`](./postgresql/04_lost_update.sql) | [`04_lost_update.sql`](./mysql/04_lost_update.sql) | [`03_lost_update.js`](./mongodb/03_lost_update.js) |
| Write skew | Duas escritas em linhas diferentes quebram uma regra | [`05_write_skew.sql`](./postgresql/05_write_skew.sql) | [`05_write_skew.sql`](./mysql/05_write_skew.sql) | [`04_write_skew.js`](./mongodb/04_write_skew.js) |
| Nível por transação | O nível muda para uma transação e o padrão fica intacto | [`06_level_per_transaction.sql`](./postgresql/06_level_per_transaction.sql) | [`06_level_per_transaction.sql`](./mysql/06_level_per_transaction.sql) | [`05_read_concern.js`](./mongodb/05_read_concern.js) |
| Snapshot, não lock | A leitura repetível não trava a escrita dos outros | [`07_snapshot_without_locks.sql`](./postgresql/07_snapshot_without_locks.sql) | [`07_snapshot_without_locks.sql`](./mysql/07_snapshot_without_locks.sql) | — |

```bash
tools/run src/race_conditions/isolation/mysql/01_dirty_read.sql
tools/verify src/race_conditions/isolation      # todos, com conferência
```

Mais sobre os dois níveis mais altos em [`repeatable_read`](../repeatable_read) e [`serializable`](../serializable).

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30. Os 19 exemplos da pasta passam em `tools/verify src/race_conditions/isolation`.
