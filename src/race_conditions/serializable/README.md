# Serializable — Race conditions

## Intenção

*Forçar que o resultado das transações seja o de uma somente após a outra, no nível de isolamento mais alto e menos performático, e saber o que a aplicação tem de fazer em cada banco para isso.*

---

## Regra de conduta

### O que fazer

- Use `SERIALIZABLE` quando o resultado tem de ser o de uma tx somente após a outra. É o mais alto nível de isolamento e o menos performático.
- Trate o retry em toda tx nesse nível: o banco aborta a tx que quebraria a ordem (`40001` no PostgreSQL, `1213` no MySQL, `WriteConflict` 112 no MongoDB), e ela tem de ser repetida inteira. Sem o retry, a troca que no `REPEATABLE READ` do PostgreSQL terminava em (`bb`, `aa`) passa a devolver o erro `40001` a quem chamou ([`postgresql/01_swap_serializable.sql`](./postgresql/01_swap_serializable.sql)).
- Não conte com fila no PostgreSQL: as duas tx gravam ao mesmo tempo, sem esperar, e a segunda só recebe o erro no `COMMIT` ([`postgresql/01_swap_serializable.sql`](./postgresql/01_swap_serializable.sql)).

### Como fazer

- **PostgreSQL:** abra a tx com `BEGIN ISOLATION LEVEL SERIALIZABLE` e repita quando receber `40001`. O erro veio no próprio `COMMIT`, então o retry envolve a tx inteira, do `BEGIN` ao `COMMIT` ([`postgresql/01_swap_serializable.sql`](./postgresql/01_swap_serializable.sql)).
- **MySQL:** rode `SET TRANSACTION ISOLATION LEVEL SERIALIZABLE` antes de cada `START TRANSACTION`: ele vale só para a transação seguinte, então o retry repete o `SET`. Repita quando receber deadlock, `1213` ([`mysql/01_swap_serializable.sql`](./mysql/01_swap_serializable.sql)).
- **MongoDB:** não existe o nível. Faça as transações que não podem se cruzar escreverem primeiro num mesmo documento de guarda, dentro de `session.withTransaction`, que repete sozinho quem recebe `WriteConflict` (112). Trecho de [`mongodb/01_serial_by_conflict.js`](./mongodb/01_serial_by_conflict.js):

  ```js
      await session.withTransaction(async () => {
        attempts += 1;
        // a primeira operação é a escrita no documento de guarda: é ela que força a fila
        await database.swap_guards.updateOne({ _id: "swap_rows" }, { $inc: { turns: 1 } });
        await database.swap_rows.countDocuments({ val: from });                 // a aplicação lê...
        await sleep(20);                                                        // ...trabalha...
        await database.swap_rows.updateMany({ val: from }, { $set: { val: to } }); // ...e grava
      });
  ```

- **PostgreSQL:** tenha índice na coluna do filtro das consultas da tx. Sem ele, de 20 tx que alteravam 20 linhas diferentes, 1 commitou e 19 receberam `40001`; com ele, as 20 commitaram ([`postgresql/03_index_reduces_conflicts.sql`](./postgresql/03_index_reduces_conflicts.sql)).

### Quando fazer

- Use quando as tx leem as mesmas linhas e gravam em linhas diferentes, como na troca deste tema: o `SERIALIZABLE` aborta uma delas ([`postgresql/01_swap_serializable.sql`](./postgresql/01_swap_serializable.sql)), e o `REPEATABLE READ` do PostgreSQL deixa a troca passar sem erro ([`repeatable_read`](../repeatable_read)).
- Não use onde o conflito é frequente: de 20 tx simultâneas sobre as mesmas linhas, entre 15 e 19 foram abortadas no PostgreSQL e no MySQL ([`postgresql/02_parallel_swap.sql`](./postgresql/02_parallel_swap.sql), [`mysql/02_parallel_swap.sql`](./mysql/02_parallel_swap.sql)).
- No MySQL, lembre que nesse nível ler trava: um `SELECT` comum segura um lock compartilhado em cada linha examinada até o fim da tx, e a escrita de outra sessão espera ([`mysql/03_reads_take_locks.sql`](./mysql/03_reads_take_locks.sql)).

### Quando pedir autorização ao desenvolvedor

- Antes de pôr uma transação em `SERIALIZABLE` sem a feature pedir: quando não houver descrito de forma implícita ou explícita qual nível de isolamento usar, pergunte ao desenvolvedor sobre o isolamento naquela transação, tabela ou banco ([`isolation`](../isolation)).
- Antes de usar `SERIALIZABLE` no lugar do lock pessimista para resolver uma disputa: deixar o banco detectar o conflito é lock otimista, e o otimista só entra quando o desenvolvedor fala de forma explícita que pode ([`concurrency_control`](../concurrency_control)).
- Antes de trocar o nível de isolamento padrão do banco para `SERIALIZABLE`: o nível se pede por transação.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## Sobre o serializable

```text
tx1 muda de aa para bb
tx2 muda de bb para aa

aa           bb            aa
      tx1 =>      tx2 =>
bb           bb            aa
```

No padrão de serialização forçamos uma sincronia de tx: o resultado é sempre o de uma tx ocorrendo somente após a outra. É o mais alto nível de isolamento e o menos performático.

Cada banco chega a esse resultado de um jeito, e a tx que o banco aborta tem de ser repetida:

- **PostgreSQL:** as duas tx gravam ao mesmo tempo, sem esperar, e o segundo `COMMIT` falha com `40001` ([`postgresql/01_swap_serializable.sql`](./postgresql/01_swap_serializable.sql)).
- **MySQL:** tx2 espera tx1. Se as duas leram antes de gravar, uma delas recebe deadlock, `1213` ([`mysql/01_swap_serializable.sql`](./mysql/01_swap_serializable.sql)).
- **MongoDB:** não tem o nível. A ordem vem de uma escrita num mesmo documento de guarda, e quem chega depois recebe `WriteConflict` (112) ([`mongodb/01_serial_by_conflict.js`](./mongodb/01_serial_by_conflict.js)).

> Complemento, medido em [`postgresql/02_parallel_swap.sql`](./postgresql/02_parallel_swap.sql) e [`mysql/02_parallel_swap.sql`](./mysql/02_parallel_swap.sql): o custo aparece como trabalho refeito. De 20 transações simultâneas sobre as mesmas 10 linhas, de 1 a 5 commitaram no PostgreSQL e 1 no MySQL; as outras foram abortadas e teriam de ser repetidas pela aplicação.

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos rodam o mesmo cenário na tabela `swap_rows (id, val)`, primeiro com as duas transações abertas ao mesmo tempo e depois com 20 conexões simultâneas que sorteiam a direção da troca. No fim conferem que a tabela ficou com um valor só, que é o resultado de uma tx após a outra (na tabela abaixo, "serial").

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 |
| --- | --- | --- | --- |
| Como se pede | `BEGIN ISOLATION LEVEL SERIALIZABLE` | `SET TRANSACTION ISOLATION LEVEL SERIALIZABLE` antes de `START TRANSACTION` (vale só para a transação seguinte) | Não existe |
| Mecanismo | Otimista: ninguém espera, o banco anota leituras (`SIReadLock`) e aborta no conflito | Pessimista: `SELECT` comum vira `FOR SHARE`; a ordem vem dos locks | Conflito de escrita forçado num documento de guarda |
| A troca `aa`/`bb`, só com os `UPDATE` | As duas gravam sem esperar; o segundo `COMMIT` falha com `40001` | tx2 espera tx1; nenhum erro | Sem guarda: (`bb`, `aa`), sem erro |
| A troca, lendo antes de gravar | Igual: `40001` no segundo `COMMIT` | As duas leem; o primeiro `UPDATE` espera, o segundo recebe `1213` | Com guarda: `WriteConflict` (112) em quem chega depois |
| Estado final depois do retry | (`aa`, `aa`) ou (`bb`, `bb`), conforme quem commitou primeiro | (`aa`, `aa`) | (`aa`, `aa`) |
| Leitura bloqueia escrita de outra sessão? | Não | Sim: a escrita espera a transação leitora terminar. Em `REPEATABLE READ` não espera | Não |
| 20 transações concorrentes sobre as mesmas 10 linhas | De 1 a 5 commitaram em quatro execuções; as outras, `40001`. Estado final sempre serial | 1 commitou, 19 × `1213`, nas quatro execuções. Estado final sempre serial | As 20 commitaram, em 171 a 182 tentativas (três execuções). Estado final sempre serial |
| 20 transações, cada uma numa linha **diferente** | Sem índice no filtro: 1 commitou, 19 × `40001`. Com índice: 20 commitaram | — | — |
| Erro que a aplicação repete | `40001` | `1213` | 112, com o rótulo `TransientTransactionError` |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| A troca em `SERIALIZABLE` | Com as duas abertas, o resultado é serial; um lado precisa de retry | [`01_swap_serializable.sql`](./postgresql/01_swap_serializable.sql) | [`01_swap_serializable.sql`](./mysql/01_swap_serializable.sql) | [`01_serial_by_conflict.js`](./mongodb/01_serial_by_conflict.js) |
| 20 transações concorrentes | O estado final é sempre serial; a conta de abortos é o preço | [`02_parallel_swap.sql`](./postgresql/02_parallel_swap.sql) | [`02_parallel_swap.sql`](./mysql/02_parallel_swap.sql) | (mesmo arquivo `01`) |
| O custo específico de cada banco | PostgreSQL: sem índice, aborta até quem não disputava. MySQL: a leitura trava a escrita | [`03_index_reduces_conflicts.sql`](./postgresql/03_index_reduces_conflicts.sql) | [`03_reads_take_locks.sql`](./mysql/03_reads_take_locks.sql) | — |

A disputa de duas transações pela mesma linha em `SERIALIZABLE` está em [`concurrency_control`](../concurrency_control) (`postgresql/05_optimistic_serializable.sql` e `mysql/05_serializable_is_locking.sql`).

```bash
tools/run src/race_conditions/serializable/postgresql/01_swap_serializable.sql
tools/verify src/race_conditions/serializable      # todos, com conferência
```

Trecho da saída real da troca no PostgreSQL, a partir do primeiro `COMMIT`:

```text
[T1] COMMIT
    COMMIT
[T2] COMMIT
    ERRO 40001: could not serialize access due to read/write dependencies among transactions
[T2] BEGIN ISOLATION LEVEL SERIALIZABLE
    BEGIN
[T2] UPDATE swap_rows SET val = 'aa' WHERE val = 'bb'
    UPDATE 2
[T2] COMMIT
    COMMIT
```

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30. Os 7 exemplos da pasta passam em `tools/verify src/race_conditions/serializable`. As contagens de commits e de erros dos exemplos de 20 conexões variam a cada execução; o que não varia é o estado final serial.
