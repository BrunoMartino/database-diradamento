# SELECT ... FOR UPDATE: a mecânica do lock de linha — Race conditions

## Intenção

*Travar a linha no momento em que ela é lida, para que quem disputa a mesma linha espere, releia o valor já gravado e decida certo.*

---

## Regra de conduta

### O que fazer

- Trave antes de decidir: se a operação é "ler, verificar uma condição e modificar", leia com `SELECT ... FOR UPDATE`, em vez de ler, decidir e torcer. É o lock pessimista, o padrão do repositório ([`concurrency_control`](../concurrency_control)).
- Use o `FOR UPDATE` só dentro de uma transação, e mantenha a transação curta: o lock vive até o fim dela. Em autocommit ele nasce e morre no próprio `SELECT` ([`postgresql/02_three_rules.sql`](./postgresql/02_three_rules.sql)).
- Trave sempre na mesma ordem: deadlock pode acontecer se a ordem de aquisição dos locks variar ([`deadlocks`](../deadlocks)).
- Em fila de jobs com vários workers, use `FOR UPDATE SKIP LOCKED`: ninguém espera, cada worker pega um job. No InnoDB, com `FOR UPDATE` simples os workers que esperavam foram abortados com deadlock `1213` ([`mysql/05_skip_locked_queue.sql`](./mysql/05_skip_locked_queue.sql)).
- No MySQL, entenda os índices da query antes de travar: o alcance do lock depende do índice e da condição.

### Como fazer

O código está em [Em código](#em-código).

- **Ler, decidir e escrever.** `BEGIN`; `SELECT ... FOR UPDATE`; a aplicação decide com o valor travado; `UPDATE`; `COMMIT`, que libera o lock e acorda o próximo da fila ([`postgresql/01_lost_update_timeline.sql`](./postgresql/01_lost_update_timeline.sql)).
- **Quem vai escrever pede `FOR UPDATE` desde a leitura.** `FOR SHARE` segura a linha para quem não vai gravá-la: duas transações que leem com `FOR SHARE` e depois gravam a mesma linha entram em deadlock, e o banco aborta uma ([`postgresql/03_for_share.sql`](./postgresql/03_for_share.sql), [`mysql/03_for_share.sql`](./mysql/03_for_share.sql)).
- **Não esperar, ou esperar com limite.** `NOWAIT` falha na hora: `55P03` no PostgreSQL, `3572` no MySQL. Com limite: `lock_timeout` no PostgreSQL (`55P03`) e `innodb_lock_wait_timeout` no MySQL (`1205`). Depois do erro, no PostgreSQL a transação está abortada e só aceita `ROLLBACK`; no MySQL ela continua aberta com as escritas anteriores dentro, e a aplicação tem de escolher entre seguir e desfazer ([`postgresql/04_nowait.sql`](./postgresql/04_nowait.sql), [`mysql/04_nowait.sql`](./mysql/04_nowait.sql)).
- **No MySQL, confira o índice antes de usar `FOR UPDATE` fora da chave primária.** Sem índice na condição, a consulta que devolve 2 linhas travou as 8 da tabela; com índice, travou as entradas que casam e o intervalo até a próxima ([`mysql/07_lock_scope.sql`](./mysql/07_lock_scope.sql)).
- **Fila com claim por status.** No PostgreSQL, num comando só (`UPDATE ... WHERE id = (SELECT ... FOR UPDATE SKIP LOCKED) RETURNING`); no MySQL, `SELECT ... FOR UPDATE SKIP LOCKED` seguido de `UPDATE` na mesma transação; no MongoDB, `findOneAndUpdate` mudando o status no filtro. Grave um prazo no job, confira o dono ao concluir e faça o processamento idempotente: o mesmo job pode ser entregue duas vezes ([`postgresql/06_claim_by_status.sql`](./postgresql/06_claim_by_status.sql), [`mysql/06_claim_by_status.sql`](./mysql/06_claim_by_status.sql), [`mongodb/06_claim_by_status.js`](./mongodb/06_claim_by_status.js)).

### Quando fazer

- **`SELECT ... FOR UPDATE`:** quando precisa ler, decidir e escrever na mesma linha, e pode esperar.
- **`SKIP LOCKED`:** fila de jobs, quando qualquer linha serve. Não use para ler dados de negócio: ele pula as linhas travadas, e a consulta devolve um retrato incompleto de propósito ([`postgresql/05_skip_locked_queue.sql`](./postgresql/05_skip_locked_queue.sql)).
- **`NOWAIT`:** quando a requisição deve falhar em vez de esperar.
- **No MongoDB** não há lock de linha estilo `FOR UPDATE`: decisão sobre um documento é update condicional atômico; sobre vários documentos, transação com retry em conflito.
- **Não use** para decremento simples, em que nem precisa ler ([`last_item_problem`](../last_item_problem)), nem quando não há linha para travar: sobre uma linha que não existe, o `FOR UPDATE` do PostgreSQL não trava nada ([`check_for_absence`](../check_for_absence), [`postgresql/02_nothing_to_lock.sql`](../check_for_absence/postgresql/02_nothing_to_lock.sql)).

### Quando pedir autorização ao desenvolvedor

- Antes de trocar o `FOR UPDATE` por lock otimista: só quando o desenvolvedor falar de forma explícita que pode. Congestão crônica de escrita é falha no schema/modelo/desenho do banco, não é a troca do lock que vai resolver (regra de [`concurrency_control`](../concurrency_control)).
- Antes de trocar o nível de isolamento da transação ou do banco para mudar o alcance do lock: quando o nível não está descrito, pergunte (regra de [`isolation`](../isolation)).
- Antes de criar índice numa tabela em uso para reduzir o que o `FOR UPDATE` trava, e antes de mudar `lock_timeout` ou `innodb_lock_wait_timeout` no servidor.
- O que responder a quem encontra a linha ocupada (esperar, falhar com `NOWAIT`, limite de espera) e o prazo de reentrega de um job são regra de negócio. Vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## Isolamento não é lock: travar antes de decidir

No InnoDB, o padrão é `REPEATABLE READ`, mas um `SELECT` comum é uma leitura consistente sem lock: ele lê de um snapshot e não impede ninguém de modificar a linha depois. Isolamento define o que a sua transação enxerga; não significa "ninguém mexe no que eu li".

Se a operação é "ler, verificar uma condição e modificar", você precisa de uma *locking read*: `SELECT ... FOR UPDATE`. A segunda transação espera a primeira dar commit ou rollback e só então decide, já enxergando o estoque atualizado. O modelo mental é travar antes de decidir, em vez de ler, decidir e torcer:

```mermaid
flowchart LR
    A["1 · LOCK + READ<br/>SELECT ... FOR UPDATE"] --> B["2 · CHECK<br/>a aplicação decide<br/>com a linha travada"]
    B --> C["3 · UPDATE<br/>grava a decisão"]
    C --> D["4 · COMMIT<br/>libera o lock"]
```

**`FOR UPDATE` não trava a tabela inteira, desde que a condição use um índice.** No InnoDB o lock é de linha (registro do índice), mas o alcance exato depende do índice e da condição: consulta por faixa pega *gap locks* e *next-key locks*, e sem índice na condição a consulta que devolve 2 linhas travou as 8 da tabela ([`mysql/07_lock_scope.sql`](./mysql/07_lock_scope.sql)). No PostgreSQL o lock fica na própria linha: a mesma consulta trava só as 2 linhas que devolve, com ou sem índice, e não existe lock de intervalo ([`postgresql/07_lock_scope.sql`](./postgresql/07_lock_scope.sql)). Entender concorrência no MySQL exige entender os índices da query.

Quando usar lock pessimista ou otimista é assunto de [`concurrency_control`](../concurrency_control). O mesmo cenário, com a transação sozinha e com a alternativa atômica, está em [`last_item_problem`](../last_item_problem).

## SELECT FOR UPDATE: a mecânica do lock

A mecânica do `FOR UPDATE`: a linha do tempo das duas transações com e sem lock e as considerações de implementação.

**A ideia que fica:** lost update; o segundo espera, relê e decide certo.

### O nome técnico do bug: lost update

Duas transações leem o mesmo valor, as duas escrevem por cima, e uma atualização se perde. No exemplo deste tema: dois pedidos criados e o estoque decrementado uma vez só.

Sem lock:

| Tempo | Transação 1 | Transação 2 | No banco |
| --- | --- | --- | --- |
| t1 | `SELECT stock` → 1 | | stock = 1 |
| t2 | | `SELECT stock` → 1 | stock = 1 |
| t3 | `UPDATE ... SET stock = 0` | | stock = 0 |
| t4 | | `UPDATE ... SET stock = 0` ⏳ espera o `COMMIT` da transação 1 e passa | stock = 0 |
| t5 | `INSERT` pedido, `COMMIT` | `INSERT` pedido, `COMMIT` | 💥 2 pedidos, 1 decremento |

O `UPDATE` de t4 espera porque a escrita trava a linha sozinha, mas esse lock chega tarde: a decisão já tinha sido tomada em t2 ([`postgresql/01_lost_update_timeline.sql`](./postgresql/01_lost_update_timeline.sql), [`mysql/01_lost_update_timeline.sql`](./mysql/01_lost_update_timeline.sql)).

Com `FOR UPDATE`:

| Tempo | Transação 1 | Transação 2 | No banco |
| --- | --- | --- | --- |
| t1 | `SELECT ... FOR UPDATE` → 1 🔒 | | stock = 1, linha travada |
| t2 | | `SELECT ... FOR UPDATE` ⏳ espera | stock = 1 |
| t3 | `UPDATE` + `INSERT` pedido | ⏳ | stock = 0 (sem commit) |
| t4 | `COMMIT` 🔓 | acorda e lê stock = 0 | stock = 0 |
| t5 | | a lógica recusa: "esgotado" | ✅ 1 pedido, 1 decremento |

### Como o FOR UPDATE funciona, em três regras

- Adquire lock exclusivo nas linhas lidas; ninguém mais modifica até o commit ou rollback.
- Outro `SELECT ... FOR UPDATE` nas mesmas linhas bloqueia esperando.
- `SELECT` comum pode continuar lendo: lock de escrita não é invisibilidade. Ele passa na hora e devolve o último valor confirmado. No PostgreSQL não espera em nenhum nível; no InnoDB depende do isolamento: em `SERIALIZABLE` todo `SELECT` comum é tratado como `FOR SHARE` e passa a esperar ([`postgresql/02_three_rules.sql`](./postgresql/02_three_rules.sql), [`mysql/02_three_rules.sql`](./mysql/02_three_rules.sql)).

**O segundo comprador não recebe erro.** Ele espera, acorda depois do commit do primeiro, lê `stock = 0` e a própria lógica dele recusa a compra. A serialização transforma a corrida numa fila curta e correta.

### Considerações práticas

- **Só dentro de transação.** O lock vive até o fim dela. Fora de uma transação, não há o que segurar.
- **Contenção.** Se muita gente disputa a mesma linha, todo mundo entra na fila. Numa fila de jobs com `FOR UPDATE` simples, os workers do PostgreSQL esperam um pelo outro; no InnoDB, os que esperavam foram abortados com deadlock `1213` ([`postgresql/05_skip_locked_queue.sql`](./postgresql/05_skip_locked_queue.sql), [`mysql/05_skip_locked_queue.sql`](./mysql/05_skip_locked_queue.sql)).
- **Deadlock.** Pode acontecer se a ordem de aquisição dos locks variar.
- **Variações por banco.** No PostgreSQL e no MySQL 8.4: `FOR SHARE`, `NOWAIT` (falha em vez de esperar, com `55P03` no PostgreSQL e `3572` no MySQL) e `SKIP LOCKED` (pula linhas travadas, ideal para fila de jobs) ([`mysql/03_for_share.sql`](./mysql/03_for_share.sql), [`mysql/04_nowait.sql`](./mysql/04_nowait.sql), [`mysql/05_skip_locked_queue.sql`](./mysql/05_skip_locked_queue.sql)).

> Complemento, medido em [`postgresql/03_for_share.sql`](./postgresql/03_for_share.sql) e [`mysql/03_for_share.sql`](./mysql/03_for_share.sql): com `FOR SHARE`, vários leitores seguram a linha ao mesmo tempo e quem quer escrever espera todos. Duas transações que leem com `FOR SHARE` e depois gravam a mesma linha entram em deadlock, e o banco aborta uma.

### Em código

SQL:

```sql
BEGIN;
SELECT stock FROM products WHERE id = 1 FOR UPDATE;  -- trava a linha
-- aplicação decide com o valor travado
UPDATE products SET stock = stock - 1 WHERE id = 1;
INSERT INTO orders (product_id, user_id, quantity) VALUES (1, 1001, 1);
COMMIT;  -- só aqui o lock é liberado e o próximo da fila acorda

-- Variações (PostgreSQL e MySQL 8.4):
SELECT * FROM products WHERE id = 1 FOR UPDATE NOWAIT;       -- erro imediato se travado
SELECT * FROM jobs WHERE status = 'pending'
ORDER BY created_at LIMIT 1 FOR UPDATE SKIP LOCKED;          -- fila: cada worker pega um
```

MongoDB:

```js
// Mongo não tem lock de linha estilo FOR UPDATE. Os equivalentes práticos:

// 1) "Claim" atômico de um documento (o SKIP LOCKED da fila de jobs):
const job = await db.jobs.findOneAndUpdate(
  { status: "pending" },
  { $set: { status: "processing", workerId: 7, startedAt: new Date() } },
  { sort: { createdAt: 1 }, returnDocument: "after" }
);
// Dois workers nunca pegam o mesmo job: quem atualiza primeiro muda o status
// e o documento sai do filtro do outro. Sem espera, sem lock explícito.

// 2) Decisão sobre um documento: update condicional atômico (ver ../last_item_problem).
// 3) Decisão sobre vários documentos: transação com retry em conflito.
```

> Complemento, medido em [`postgresql/06_claim_by_status.sql`](./postgresql/06_claim_by_status.sql), [`mysql/06_claim_by_status.sql`](./mysql/06_claim_by_status.sql) e [`mongodb/06_claim_by_status.js`](./mongodb/06_claim_by_status.js): no claim por status o banco não sabe quando o worker morre, e o job fica preso em `processing`. Com um prazo no job (`locked_until`) e retomada de job vencido, a conclusão tem de conferir o dono (`WHERE id = 1 AND worker = 1`), e o mesmo job pode ser entregue duas vezes (`attempts = 2`).

Este tema é o mais "manual" do assunto: correto, mas sem a profundidade de [`last_item_problem`](../last_item_problem) (isolamento) nem o caso real de [`check_for_absence`](../check_for_absence). Vale como referência rápida da mecânica do lock e das variações `NOWAIT` e `SKIP LOCKED`.

**Frase de entrevista:**

> "`FOR UPDATE` serializa quem disputa a mesma linha: o segundo espera, relê o estado já commitado e decide certo, ao custo de contenção e risco de deadlock, que eu mitigo com transação curta e ordem de lock consistente."

## Casar a ferramenta com o padrão de contenção

Não existe "a" solução; existe a ferramenta certa para cada forma de disputa. O que cabe a este tema:

| Quando | Use |
| --- | --- |
| Precisa ler, decidir e escrever na mesma linha, e pode esperar | `SELECT ... FOR UPDATE` |
| Fila de jobs, qualquer linha serve | `FOR UPDATE SKIP LOCKED`: ninguém espera, cada worker pega um job |

Em SQL, na forma do PostgreSQL. No MySQL o claim num comando só dá o erro `1093`, e não há `RETURNING`: o claim é `SELECT ... FOR UPDATE SKIP LOCKED` seguido de `UPDATE`, na mesma transação ([`mysql/06_claim_by_status.sql`](./mysql/06_claim_by_status.sql)).

```sql
-- 1) FOR UPDATE: ler-decidir-escrever serializado
BEGIN;
SELECT quantity FROM inventory WHERE product_id = 1 FOR UPDATE;
UPDATE inventory SET quantity = quantity - 3 WHERE product_id = 1;
COMMIT;

-- 2) SKIP LOCKED: claim de job sem espera
UPDATE job_queue SET status = 'processing', worker_id = 7
WHERE id = (SELECT id FROM job_queue WHERE status = 'pending'
            ORDER BY created_at LIMIT 1 FOR UPDATE SKIP LOCKED)
RETURNING id, payload;
```

```js
// 1) FOR UPDATE → update condicional atômico (1 documento) ou transação (vários)
// 2) SKIP LOCKED → claim atômico mudando o status no filtro
const job = await db.jobs.findOneAndUpdate(
  { status: "pending" },
  { $set: { status: "processing", workerId: 7 } },
  { sort: { createdAt: 1 }, returnDocument: "after" }
);
```

### O mapa que fica

Dos oito formatos de problema do [mapa do assunto](../README.md), os deste tema, com a ferramenta de cada um em SQL e em MongoDB:

| Padrão do problema | SQL | MongoDB |
| --- | --- | --- |
| Ler, decidir e escrever na mesma linha | `SELECT ... FOR UPDATE` em transação curta | update condicional; transação se forem vários docs |
| Fila de jobs, vários workers | `FOR UPDATE SKIP LOCKED` | claim atômico mudando status no filtro |

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos usam `products (id, name, stock)`, `orders` e `jobs (id, payload, status, worker, ...)`. Cada um repete uma parte do texto com sessões concorrentes e confere quem espera, o que lê ao acordar e que erro recebe.

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 |
| --- | --- | --- | --- |
| Quem chega depois | Espera; ao acordar lê o valor confirmado | Igual | Recebe `null` (update condicional) ou `WriteConflict` (transação), sem esperar |
| Lock compartilhado | `FOR SHARE` | `FOR SHARE` (`LOCK IN SHARE MODE` ainda é aceito) | — |
| Não esperar | `NOWAIT`: SQLSTATE `55P03` | `NOWAIT`: erro `3572` | Entre transações já é assim: `WriteConflict` na hora (ver [`concurrency_control`](../concurrency_control)) |
| Esperar com limite | `lock_timeout` (padrão 0, sem limite): `55P03` | `innodb_lock_wait_timeout` (padrão 50 s): erro `1205` | — |
| Depois do erro de lock | Transação abortada: todo comando recebe `25P02` até o `ROLLBACK` | Só o comando é desfeito; a transação segue aberta, com o que já fez | — |
| Leitura comum durante o lock | Passa, em qualquer nível | Passa em `REPEATABLE READ`; espera em `SERIALIZABLE` | — |
| O que fica travado | As linhas devolvidas, com ou sem índice | Os registros de índice percorridos, mais intervalos (gap, next-key) em `REPEATABLE READ` | — |
| `INSERT` dentro de uma faixa travada | Entra (phantom) | Espera em `REPEATABLE READ`; entra em `READ COMMITTED` | — |
| Fila com `FOR UPDATE` simples | Os 4 jobs saem, um por vez: 0,85 s no total, o último esperou cerca de 620 ms | 1 job sai; os 3 workers que esperavam são abortados com deadlock (`1213`) | — |
| Fila com `FOR UPDATE NOWAIT` | 1 job sai; 3 workers recebem `55P03` em vez de pegar outro job | 1 job sai; 3 workers recebem `3572` | — |
| Fila com `FOR UPDATE SKIP LOCKED` | 4 jobs, um para cada worker, em 0,24 s; espera máxima por lock de 7 a 21 ms | 4 jobs em 0,23 s; espera máxima de 0 a 1 ms | `findOneAndUpdate` mudando o status no filtro |
| Claim num comando só | `UPDATE ... WHERE id = (SELECT ... FOR UPDATE SKIP LOCKED) RETURNING` | Não: erro `1093`, e não há `RETURNING`. `SELECT ... FOR UPDATE SKIP LOCKED` + `UPDATE` na mesma transação | `findOneAndUpdate` |

As três linhas de fila foram medidas com 4 workers e 200 ms por job, cada worker segurando o lock enquanto processa. Nenhum job foi pego duas vezes em nenhuma combinação. Os tempos são da máquina de teste, sob carga de outros processos: o que importa é a proporção (4 jobs de 200 ms em fila contra 4 em paralelo).

O alcance do lock no InnoDB, medido com `performance_schema.data_locks` numa tabela de 8 linhas, em `REPEATABLE READ` (no PostgreSQL, a extensão `pgrowlocks` mostra as linhas travadas):

| Consulta com `FOR UPDATE` | Linhas devolvidas | Locks de registro |
| --- | --- | --- |
| `WHERE category = 'book'`, sem índice em `category` | 2 | 9: as 8 linhas e o fim do índice (`supremum`) |
| A mesma, com índice em `category` | 2 | 5: 2 entradas do índice, 2 linhas e o intervalo até a próxima categoria (`X,GAP`) |
| `WHERE id BETWEEN 30 AND 50` | 3 | 3: o registro 30 e os registros 40 e 50 com o intervalo anterior a cada um (next-key) |
| `WHERE id > 60` | 2 | 3: 70, 80 e o `supremum`, que cobre tudo depois do último registro |

Efeitos medidos: sem índice, um `UPDATE` numa linha que nem estava no resultado fica esperando; com índice, um `INSERT` de um novo `'book'` espera; na faixa, `INSERT` do id 35 espera e do id 55 entra. Em `READ COMMITTED` o InnoDB não usa gap lock e solta a linha que não casou: 1 lock para 1 linha, e o `INSERT` que casaria com a condição entra.

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| Lost update | A mesma linha do tempo sem lock e com lock na leitura | [`01_lost_update_timeline.sql`](./postgresql/01_lost_update_timeline.sql) | [`01_lost_update_timeline.sql`](./mysql/01_lost_update_timeline.sql) | [`01_lost_update_timeline.js`](./mongodb/01_lost_update_timeline.js) |
| As três regras | Escrita espera, outro `FOR UPDATE` espera, leitura comum passa; fora de transação não há lock | [`02_three_rules.sql`](./postgresql/02_three_rules.sql) | [`02_three_rules.sql`](./mysql/02_three_rules.sql) | (ver [`concurrency_control`](../concurrency_control)) |
| `FOR SHARE` | Leitores convivem, escrita espera; ler com `FOR SHARE` e gravar dá deadlock | [`03_for_share.sql`](./postgresql/03_for_share.sql) | [`03_for_share.sql`](./mysql/03_for_share.sql) | — |
| `NOWAIT` e timeout | Os códigos de erro e o estado da transação depois deles | [`04_nowait.sql`](./postgresql/04_nowait.sql) | [`04_nowait.sql`](./mysql/04_nowait.sql) | — |
| Fila segurando o lock | `FOR UPDATE` × `NOWAIT` × `SKIP LOCKED` com 4 workers | [`05_skip_locked_queue.sql`](./postgresql/05_skip_locked_queue.sql) | [`05_skip_locked_queue.sql`](./mysql/05_skip_locked_queue.sql) | — |
| Fila com claim por status | Nenhum job entregue duas vezes; job preso e retomada por prazo | [`06_claim_by_status.sql`](./postgresql/06_claim_by_status.sql) | [`06_claim_by_status.sql`](./mysql/06_claim_by_status.sql) | [`06_claim_by_status.js`](./mongodb/06_claim_by_status.js) |
| Alcance do lock | Quantas linhas ficam travadas, com e sem índice, e em consulta por faixa | [`07_lock_scope.sql`](./postgresql/07_lock_scope.sql) | [`07_lock_scope.sql`](./mysql/07_lock_scope.sql) | — |

```bash
tools/run src/race_conditions/select_for_update/postgresql/05_skip_locked_queue.sql
tools/verify src/race_conditions/select_for_update      # todos, com conferência
```

Trecho da saída real da fila no PostgreSQL:

```text
[paralelo x4] SELECT take_job('FOR UPDATE')
    4 sem erro, 0 com erro, em 0.85s
    respostas: 1 x job 1, 1 x job 2, 1 x job 3, 1 x job 4
[paralelo x4] SELECT take_job('FOR UPDATE NOWAIT')
    1 sem erro, 3 com erro, em 0.26s
    respostas: 1 x job 1
    3 x ERRO 55P03: could not obtain lock on row in relation "jobs"
[paralelo x4] SELECT take_job('FOR UPDATE SKIP LOCKED')
    4 sem erro, 0 com erro, em 0.24s
    respostas: 1 x job 1, 1 x job 2, 1 x job 3, 1 x job 4
```

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30. Os 16 exemplos da pasta passam em `tools/verify src/race_conditions/select_for_update`.
