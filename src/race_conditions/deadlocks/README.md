# Deadlocks — Race conditions

## Intenção

*Evitar que duas transações fiquem esperando uma pela outra para sempre e, quando acontecer, tratar o erro do banco como um desfecho previsto: desfazer e repetir.*

---

## Regra de conduta

### O que fazer

- **Deixe a aplicação pronta para retry da transação.** Lock resolve um problema e cria outro, o deadlock: aplicação em produção precisa estar pronta para retry da transação.
- **Trate o retry-on-deadlock como parte do desenho, não como exceção**, em toda transação com locks múltiplos.
- **Trave sempre em ordem consistente.** O deadlock pode acontecer se a ordem de aquisição dos locks variar.
- **Mantenha a transação curta.** O risco de deadlock se mitiga com transação curta e ordem de lock consistente.
- **Não escreva código que dependa de qual transação o banco aborta.** No PostgreSQL, os mesmos comandos na mesma ordem abortaram lados diferentes quando só o `deadlock_timeout` de cada sessão mudou ([`postgresql/01_deadlock.sql`](./postgresql/01_deadlock.sql)).

### Como fazer

- **Ordem fixa.** Trave tudo de uma vez, em ordem de id, antes de alterar. Trecho de [`postgresql/03_lock_ordering.sql`](./postgresql/03_lock_ordering.sql), com o pedido que chegou como "produto 2, depois produto 1"; no MySQL é igual ([`mysql/03_lock_ordering.sql`](./mysql/03_lock_ordering.sql)):

  ```sql
  BEGIN;
  SELECT id FROM products WHERE id IN (2, 1) ORDER BY id FOR UPDATE;
  UPDATE products SET stock = stock - 1 WHERE id IN (1, 2);
  COMMIT;
  ```

- **Retry.** Ao receber o erro de deadlock (`40P01` no PostgreSQL, `1213` no MySQL), desfaça e repita a transação inteira, com limite de tentativas e espera aleatória, maior a cada tentativa. Trecho de [`mysql/04_retry.sql`](./mysql/04_retry.sql), em que uma procedure faz o papel da aplicação e este bloco roda dentro de um laço, até confirmar ([`postgresql/04_retry.sql`](./postgresql/04_retry.sql) faz o mesmo com `EXCEPTION WHEN deadlock_detected`):

  ```sql
  DECLARE EXIT HANDLER FOR 1213
  BEGIN
      IF v_attempts >= 50 THEN
          RESIGNAL;  -- limite de tentativas: desiste e devolve o erro (alto aqui, porque o cenário força a disputa)
      END IF;
      DO SLEEP(RAND() * 0.05 * v_attempts);  -- espera aleatória, maior a cada tentativa
  END;
  START TRANSACTION;
  UPDATE products SET stock = stock - 1 WHERE id = p_first;
  DO SLEEP(0.05);  -- a aplicação trabalhando entre um item e outro
  UPDATE products SET stock = stock - 1 WHERE id = p_second;
  COMMIT;
  ```

- **Depois do erro, no PostgreSQL:** mande `ROLLBACK` antes de qualquer outro comando. A sessão da vítima fica em `idle in transaction (aborted)` e recusa tudo com `25P02`; os locks dela já foram soltos no momento do erro ([`postgresql/02_after_the_error.sql`](./postgresql/02_after_the_error.sql)).
- **Depois do erro, no MySQL:** não envie os comandos seguintes da transação: depois do `1213` a sessão volta ao autocommit, e cada comando enviado mesmo assim foi confirmado sozinho, deixando metade do pedido gravada. No timeout de lock (`1205`) o InnoDB desfez só o comando e manteve a transação aberta com os locks: mande `ROLLBACK` explícito antes de repetir ([`mysql/02_after_the_error.sql`](./mysql/02_after_the_error.sql)).
- **No MongoDB:** use `session.withTransaction`, que já faz retry automático dos erros com o rótulo `TransientTransactionError` (código em [Em código: MongoDB](#em-código-mongodb)). A função passada a ele tem de poder rodar várias vezes: foram cerca de 10 tentativas por pedido ([`mongodb/04_retry.js`](./mongodb/04_retry.js)).

### Quando fazer

- **Ordem fixa:** sempre que a transação trava mais de uma linha, ou mais de uma chave de advisory lock ([`advisory_locks`](../advisory_locks)), no PostgreSQL e no MySQL. Com 10 pedidos simultâneos em ordens opostas, ela entregou os 10 sem erro e sem repetir nada ([`postgresql/03_lock_ordering.sql`](./postgresql/03_lock_ordering.sql), [`mysql/03_lock_ordering.sql`](./mysql/03_lock_ordering.sql)).
- **Retry:** em volta de toda transação com locks múltiplos, mesmo com ordem fixa. Sozinho, ele entregou os mesmos 10 pedidos refazendo trabalho (49 a 100 tentativas no PostgreSQL, 19 ou 20 no MySQL): use a ordem fixa onde o código controla os locks e o retry para o que escapar ([`postgresql/04_retry.sql`](./postgresql/04_retry.sql), [`mysql/04_retry.sql`](./mysql/04_retry.sql)).
- **O deadlock aparece também sem ordem inversa escrita no código**, e aí só o retry cobre: ler com `FOR SHARE` e depois gravar a mesma linha ([`03_for_share.sql`](../select_for_update/postgresql/03_for_share.sql)); no InnoDB, `FOR UPDATE` sobre uma linha que não existe seguido de `INSERT` ([`02_gap_lock_deadlock.sql`](../check_for_absence/mysql/02_gap_lock_deadlock.sql)), fila de jobs com `FOR UPDATE` simples ([`05_skip_locked_queue.sql`](../select_for_update/mysql/05_skip_locked_queue.sql)) e transação `SERIALIZABLE` que lê e depois grava ([`05_serializable_is_locking.sql`](../concurrency_control/mysql/05_serializable_is_locking.sql)).
- **No MongoDB não há deadlock para evitar:** uma transação não espera a outra, recebe `WriteConflict` (112) na hora. A ordem fixa não elimina a repetição (77 a 92 tentativas, contra 95 a 119 sem ela): o que resolve é o retry ([`mongodb/01_write_conflict_instead.js`](./mongodb/01_write_conflict_instead.js), [`mongodb/04_retry.js`](./mongodb/04_retry.js)).

### Quando pedir autorização ao desenvolvedor

- Antes de trocar o lock pessimista pelo otimista para fugir de deadlock. O padrão vai ser sempre o lock pessimista, a menos que o desenvolvedor fale de forma explícita que pode usar o otimista ([`concurrency_control`](../concurrency_control)).
- Antes de mudar `deadlock_timeout`, `lock_timeout` ou `innodb_lock_wait_timeout` num banco em uso. Os exemplos mudam `deadlock_timeout` só na sessão de teste.
- Antes de definir o limite de tentativas do retry e o que o cliente recebe quando o limite acaba.
- Antes de pôr retry automático em volta de uma transação que também age fora do banco (envia e-mail, faz cobrança): ela vai rodar mais de uma vez.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## Sobre deadlocks

### Lock resolve um problema e cria outro: deadlock

Duas transações travando linhas em ordem inversa esperam uma à outra; o banco detecta e mata uma. O InnoDB detecta na hora em que o lock que fecha o ciclo é pedido e devolve o erro `1213` ([`mysql/01_deadlock.sql`](./mysql/01_deadlock.sql)); o PostgreSQL detecta depois de `deadlock_timeout` (padrão 1 s) e devolve `40P01` ([`postgresql/01_deadlock.sql`](./postgresql/01_deadlock.sql)). No MongoDB não há ciclo: transação não espera transação, e quem escreve depois recebe `WriteConflict` (112) ([`mongodb/01_write_conflict_instead.js`](./mongodb/01_write_conflict_instead.js)). Aplicação em produção precisa estar pronta para retry da transação.

**Dois pedidos, os mesmos itens, ordem inversa.** Cada transação decrementa dois produtos. Uma instrução de cada lado, e o ciclo se forma. O cenário tem dois controles: a ordem fixa de lock e o retry. Com o retry desligado, o erro chega ao cliente.

> Complemento, medido em [`postgresql/03_lock_ordering.sql`](./postgresql/03_lock_ordering.sql), [`postgresql/04_retry.sql`](./postgresql/04_retry.sql) e nos arquivos de mesmo nome do MySQL, com 10 pedidos simultâneos, metade em cada ordem: sem ordem fixa e sem retry, 1 pedido entrou e 9 receberam `40P01` no PostgreSQL 16, e 5 entraram e 5 receberam `1213` no MySQL 8.4. Com ordem fixa, 10 de 10 sem erro nos dois; com retry e sem ordem fixa, 10 de 10 em 49 a 100 tentativas (PostgreSQL) e em 19 ou 20 (MySQL).

**A pergunta certa.** Não é "qual nível de isolamento uso?", e sim: "o que acontece se duas transações executarem exatamente estas instruções ao mesmo tempo?"

### Ordem de aquisição dos locks

- O deadlock pode acontecer se a ordem de aquisição dos locks variar.
- Travar sempre em ordem consistente evita deadlock no PostgreSQL e no MySQL, também entre chaves de advisory lock ([`postgresql/03_lock_ordering.sql`](./postgresql/03_lock_ordering.sql), [`mysql/03_lock_ordering.sql`](./mysql/03_lock_ordering.sql), [`advisory_locks`](../advisory_locks)). No MongoDB a ordem fixa não elimina a repetição: quem chega depois recebe `WriteConflict` de qualquer jeito, já na primeira escrita ([`mongodb/04_retry.js`](./mongodb/04_retry.js)).

### Deadlock virou rotina

Um checkout vendia item limitado além do estoque; a equipe tentou, em sequência, transação, `SELECT FOR UPDATE` "liberalmente" e otimização de paralelismo, e continuou vendendo a mais, com deadlocks de brinde.

Ao envolver tudo em transação com locks múltiplos, precisaram de retry-on-deadlock como parte do desenho, não como exceção.

O padrão por trás desse caso está em [`check_for_absence`](../check_for_absence).

### As três famílias de solução

Race condition nasce quando uma decisão depende de um valor que pode mudar entre a leitura e a escrita. Todas as soluções fazem uma de três coisas:

- Serializar quem decide: lock ou mutex.
- Fundir verificação e escrita numa operação atômica: update condicional, upsert, constraint.
- Detectar o conflito e repetir: versão otimista, `SERIALIZABLE`, deadlock com retry.

Transação e nível de isolamento, sozinhos, não fazem nenhuma das três pela sua decisão. O deadlock com retry é da terceira família: o conflito vira erro esperado.

### Em código: MongoDB

No MongoDB, o conflito entre transações aparece como erro transitório com retry, e `session.withTransaction` já faz retry automático dos transitórios.

```js
// Se estoque e pedido precisam ser tudo-ou-nada (dois documentos),
// aí sim transação — e o conflito aparece como erro transitório com retry:
await session.withTransaction(async () => {
  const p = await db.products.findOne({ _id: 10 }, { session });
  if (!p || p.stock <= 0) throw new ConflictError("esgotado");
  await db.products.updateOne({ _id: 10 }, { $inc: { stock: -1 } }, { session });
  await db.orders.insertOne({ productId: 10, userId: 1001 }, { session });
});
```

> Complemento, medido em [`mongodb/04_retry.js`](./mongodb/04_retry.js): com `withTransaction`, os 10 pedidos em ordens opostas entraram todos, em 95 a 119 tentativas.

### Frase de entrevista

"`FOR UPDATE` serializa quem disputa a mesma linha: o segundo espera, relê o estado já commitado e decide certo, ao custo de contenção e risco de deadlock, que eu mitigo com transação curta e ordem de lock consistente."

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos rodam os dois pedidos em ordens opostas com sessões concorrentes de verdade (`products (id, name, stock)`, produtos 1 e 2) e conferem o erro que cada banco devolve, quem é abortada e o que sobra na sessão depois do erro. Os números de tentativas variam um pouco a cada execução.

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 |
| --- | --- | --- | --- |
| Quando detecta | Depois que uma sessão espera um lock por `deadlock_timeout` (padrão 1 s) | Na hora em que o lock que fecha o ciclo é pedido | Não há ciclo: transação não espera transação |
| Erro | SQLSTATE `40P01` (`deadlock_detected`) | Erro `1213` (SQLSTATE `40001`) | `WriteConflict` (112), com o rótulo `TransientTransactionError` |
| Quem é abortada | A sessão cujo `deadlock_timeout` venceu primeiro com o ciclo formado | A transação que alterou menos linhas; no empate, neste teste, a que fechou o ciclo | Quem tenta escrever num documento já escrito por outra transação aberta |
| O que acontece com a vítima | Tudo o que fez é desfeito e os locks são soltos no momento do erro | A transação inteira é desfeita e os locks são soltos no momento do erro | O servidor aborta a transação e solta o que ela segurava |
| Estado da sessão depois | Transação abortada: todo comando recebe `25P02` até o `ROLLBACK` | Sem transação: a sessão volta ao autocommit, sem novo aviso | O `commit` recebe `NoSuchTransaction` (251) |
| Quem estava esperando a vítima | Acorda antes do `ROLLBACK` da vítima; uma terceira sessão travou, com `NOWAIT`, uma linha que a vítima tinha alterado | Acorda na hora | Segue sem ter esperado |
| Timeout de lock (não é deadlock) | `lock_timeout`: `55P03`, aborta a transação | `innodb_lock_wait_timeout`: `1205`, desfaz só o comando; a transação continua aberta, com os locks (uma terceira sessão recebeu `3572` ao tentar a linha) | — |
| 10 pedidos em ordens opostas, sem ordem fixa e sem retry | 1 entrou, 9 receberam `40P01` | 5 entraram, 5 receberam `1213` | — |
| Os mesmos 10, com ordem fixa | 10 de 10, nenhum erro | 10 de 10, nenhum erro | A repetição continua: 77 a 92 tentativas |
| Os mesmos 10, sem ordem fixa e com retry | 10 de 10, em 49 a 100 tentativas | 10 de 10, em 19 ou 20 tentativas | 10 de 10, em 95 a 119 tentativas (`withTransaction`) |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| O ciclo | Como o deadlock se forma, quando é detectado e quem é abortada | [`01_deadlock.sql`](./postgresql/01_deadlock.sql) | [`01_deadlock.sql`](./mysql/01_deadlock.sql) | [`01_write_conflict_instead.js`](./mongodb/01_write_conflict_instead.js) |
| Depois do erro | O que a vítima ainda segura e em que estado a sessão fica | [`02_after_the_error.sql`](./postgresql/02_after_the_error.sql) | [`02_after_the_error.sql`](./mysql/02_after_the_error.sql) | (ver `01`) |
| Ordem fixa de lock | Travar na mesma ordem transforma o ciclo em fila | [`03_lock_ordering.sql`](./postgresql/03_lock_ordering.sql) | [`03_lock_ordering.sql`](./mysql/03_lock_ordering.sql) | (ver `04`) |
| Retry | Todos os pedidos entram, e quanto custa em tentativas | [`04_retry.sql`](./postgresql/04_retry.sql) | [`04_retry.sql`](./mysql/04_retry.sql) | [`04_retry.js`](./mongodb/04_retry.js) |

```bash
tools/run src/race_conditions/deadlocks/postgresql/02_after_the_error.sql
tools/verify src/race_conditions/deadlocks      # todos, com conferência
```

Nos exemplos SQL o retry é feito por uma função ou procedure, que faz o papel da aplicação. Os cenários do PostgreSQL mudam `deadlock_timeout` por sessão (exige superusuário) só para a vítima ser previsível e o exemplo terminar rápido.

Trecho da saída real de `postgresql/02_after_the_error.sql`. B é a vítima, e A acorda sem esperar o `ROLLBACK` de B:

```text
[A] UPDATE products SET stock = stock - 1 WHERE id = 2
    ✔ bloqueada, esperando lock
[B] UPDATE products SET stock = stock - 1 WHERE id = 1
    ✔ bloqueada, esperando lock
[B] ↳ acordou: UPDATE products SET stock = stock - 1 WHERE id = 1
    ERRO 40P01: deadlock detected
    ✔ erro 40P01, como esperado
[A] ↳ acordou: UPDATE products SET stock = stock - 1 WHERE id = 2
    UPDATE 1
    ✔ 1 linha(s), como esperado
```

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30. Os 10 exemplos da pasta passam em `tools/verify src/race_conditions/deadlocks`.
