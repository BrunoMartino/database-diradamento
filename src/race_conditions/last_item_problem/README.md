# O problema do último item — Race conditions

## Intenção

*Garantir que o último item em estoque seja vendido uma vez só quando dois compradores clicam ao mesmo tempo: a decisão de vender não pode depender de um valor lido antes da escrita.*

---

## Regra de conduta

### O que fazer

- Nunca confie na leitura que a aplicação fez: mova a condição para dentro da operação de escrita ou trave a linha antes de decidir.
- Siga a regra de [`concurrency_control`](../concurrency_control): o padrão é sempre o lock pessimista, a menos que o desenvolvedor fale de forma explícita que pode usar o otimista.
- Para decremento simples (estoque, vagas, créditos), use o update atômico condicional: é o padrão desse caso e nem precisa ler. Isso não contraria a regra acima, porque ele não é lock otimista: não lê antes, não carrega `version`, e o próprio `UPDATE` trava a linha enquanto grava ([`postgresql/04_atomic_conditional_update.sql`](./postgresql/04_atomic_conditional_update.sql)).
- Garanta a correção no backend, no banco: botão desabilitado, loading e tela atualizada são UX. Responder "esgotado" a quem perdeu é o comportamento correto, não um erro do sistema.
- Antes de escolher nível de isolamento, faça a pergunta certa: "o que acontece se duas transações executarem exatamente estas instruções ao mesmo tempo?"

### Como fazer

O código de cada correção, em SQL e em MongoDB, está em [Em código](#em-código).

- **Update atômico condicional.** `UPDATE ... WHERE id = ? AND stock > 0` e olhe as linhas afetadas: 1 = vendeu, 0 = esgotado (409). No MongoDB é o padrão natural: `findOneAndUpdate` com `stock: { $gt: 0 }` no filtro, `null` = esgotado; se estoque e pedido precisam ser tudo-ou-nada (dois documentos), aí sim transação, com retry ([`mongodb/04_atomic_conditional_update.js`](./mongodb/04_atomic_conditional_update.js)).
- **Lock pessimista.** Dentro da transação: `SELECT ... FOR UPDATE`, decida com a linha travada, `UPDATE`, `COMMIT` ([`postgresql/03_pessimistic_lock.sql`](./postgresql/03_pessimistic_lock.sql), [`mysql/03_pessimistic_lock.sql`](./mysql/03_pessimistic_lock.sql)). No MySQL, entenda os índices da query: o alcance do lock depende deles ([`select_for_update`](../select_for_update)).
- **Lock otimista, quando autorizado.** `version` no `WHERE` e `version = version + 1` no `SET`; zero linhas quer dizer "alguém mexeu", não "esgotou": releia e tente de novo, ou responda 409. Sem retry, 5 itens e 20 compradores venderam 1 item só, e no MySQL o retry precisa de uma transação nova ([`mysql/05_optimistic_lock.sql`](./mysql/05_optimistic_lock.sql)).
- **Erros a tratar.** Esteja pronto para repetir a transação: em deadlock ([`deadlocks`](../deadlocks)), em `40001` no `REPEATABLE READ` do PostgreSQL e em `WriteConflict` (112) na transação do MongoDB ([`postgresql/02_transaction_is_not_a_lock.sql`](./postgresql/02_transaction_is_not_a_lock.sql), [`mongodb/02_transaction_write_conflict.js`](./mongodb/02_transaction_write_conflict.js)). Depois de um erro no meio da transação, mande `ROLLBACK`: no MySQL o erro desfaz só o comando, e um `COMMIT` grava o pedido sem o decremento ([`mysql/06_check_constraint.sql`](./mysql/06_check_constraint.sql)).
- **`CHECK (stock >= 0)` é rede de segurança, não correção.** Ele barra o estoque negativo quando a escrita é relativa, com erro (`23514` no PostgreSQL, `3819` no MySQL, `121` no validator do MongoDB), e não barra a escrita do valor calculado na aplicação ([`postgresql/06_check_constraint.sql`](./postgresql/06_check_constraint.sql)).

### Quando fazer

- **Update atômico condicional:** decremento simples: estoque, vagas, créditos.
- **Lock pessimista:** quando a decisão envolve ler vários campos ou linhas e calcular algo.
- **Lock otimista:** quando conflito é raro e esperar lock custaria caro (edição de documento, perfil), e só com autorização.
- **Não use, para corrigir esta corrida:** proteção no frontend; transação sem lock, contando com o nível de isolamento ([`mysql/02_transaction_is_not_a_lock.sql`](./mysql/02_transaction_is_not_a_lock.sql)); `CHECK` sozinho ([`mysql/06_check_constraint.sql`](./mysql/06_check_constraint.sql)).

### Quando pedir autorização ao desenvolvedor

- Antes de usar lock otimista (coluna `version`, com retry ou 409): só quando o desenvolvedor falar de forma explícita que pode.
- Antes de trocar o nível de isolamento da transação, da tabela ou do banco para tratar a corrida: quando o nível não está descrito, pergunte (regra de [`isolation`](../isolation)).
- Antes de criar `CHECK`, coluna `UNSIGNED` ou validator numa tabela ou coleção que já tem dados.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## Dois cliques, um item: o que acontece?

Duas requisições leem o mesmo estado, tomam a mesma decisão e escrevem, e o sistema vende o que não tem. O cenário: estoque = 1, dois cliques simultâneos. Este tema mostra o código ingênuo que quebra e apresenta três correções.

**A ideia que fica:** o bug é check-then-act; três correções, três filosofias.

### O bug: check-then-act

O bug é o padrão **check-then-act**: ler o estoque, decidir na aplicação e só depois escrever. Entre a leitura e a escrita existe uma janela onde outra requisição entra: as duas leem `stock = 1`, as duas vendem, e o estoque vai a -1 (*overselling*).

A janela entre ler e escrever: duas requisições, o mesmo último item.

```mermaid
sequenceDiagram
    participant A as Requisição A
    participant DB as Banco (stock = 1)
    participant B as Requisição B
    A->>DB: ① SELECT stock → 1
    B->>DB: ② SELECT stock → 1
    Note over A,B: janela da corrida: as duas decidem com stock = 1
    A->>DB: ③ UPDATE stock - 1 → 0
    B->>DB: ④ UPDATE stock - 1 → -1
    Note over A,B: 💥 2 pedidos para 1 item, stock = -1 (overselling)
```

> Complemento, medido em [`postgresql/01_check_then_act.sql`](./postgresql/01_check_then_act.sql), [`mysql/01_check_then_act.sql`](./mysql/01_check_then_act.sql) e [`mongodb/01_check_then_act.js`](./mongodb/01_check_then_act.js): com 20 compradores ao mesmo tempo no último item, de 16 a 20 receberam "vendido", conforme a execução e o banco.

**Frontend não resolve.** Desabilitar botão, mostrar loading, atualizar a tela: tudo isso é UX. Múltiplas abas, dispositivos, latência e chamada direta à API furam qualquer proteção do cliente. Quem garante correção é o backend, no banco.

### Três correções, três filosofias

- **Lock pessimista.** Travar a linha (`FOR UPDATE`) e serializar quem disputa.
- **Update atômico condicional.** Não ler antes; deixar o banco decidir numa operação só (`UPDATE ... WHERE stock > 0`) e olhar quantas linhas foram afetadas.
- **Lock otimista.** Assumir que conflito é raro, carregar uma `version` e só escrever se ninguém mexeu desde a leitura.

**Alguém vai ouvir "esgotado".** Um dos dois usuários vai receber "esgotado", e isso é o comportamento correto, não um erro do sistema.

### Em código

SQL:

```sql
-- (a) Lock pessimista: quem chega depois espera e relê o valor já atualizado
BEGIN;
SELECT stock FROM products WHERE id = 42 FOR UPDATE;
-- aplicação: se stock > 0, continua; senão ROLLBACK / 409
UPDATE products SET stock = stock - 1 WHERE id = 42;
INSERT INTO orders (product_id, user_id) VALUES (42, 1001);
COMMIT;

-- (b) Update atômico condicional: sem leitura prévia, sem lock explícito
UPDATE products SET stock = stock - 1
WHERE id = 42 AND stock > 0;
-- linhas afetadas = 1 → vendeu; = 0 → esgotado (409)

-- (c) Lock otimista: só escreve se a versão for a que eu li
UPDATE products
SET stock = stock - 1, version = version + 1
WHERE id = 42 AND version = 7;
-- linhas afetadas = 0 → alguém mexeu antes: reler e tentar de novo ou 409
```

> Complemento, medido em [`postgresql/04_atomic_conditional_update.sql`](./postgresql/04_atomic_conditional_update.sql) e [`mysql/04_atomic_conditional_update.sql`](./mysql/04_atomic_conditional_update.sql): o `UPDATE` de (b) trava a linha por conta própria. O segundo fica bloqueado enquanto o primeiro não confirma e, ao acordar, reavalia o `WHERE` com o valor novo: 0 linhas afetadas; se o primeiro der `ROLLBACK`, o segundo afeta 1 linha e leva o item.

> Complemento, medido em [`postgresql/05_optimistic_lock.sql`](./postgresql/05_optimistic_lock.sql), [`mysql/05_optimistic_lock.sql`](./mysql/05_optimistic_lock.sql) e [`mongodb/05_optimistic_lock.js`](./mongodb/05_optimistic_lock.js): em (c), "0 linhas" quer dizer "alguém mexeu", não "esgotou". Com 5 itens e 20 compradores que leram a mesma versão, uma tentativa só vende 1 item e deixa 4 na prateleira; com retry os 5 saem, ao custo de 40 a 105 tentativas, conforme o banco e a execução.

MongoDB:

```js
// (b) é o padrão natural no Mongo: findOneAndUpdate é atômico num documento só
const product = await db.products.findOneAndUpdate(
  { _id: 42, stock: { $gt: 0 } },
  { $inc: { stock: -1 } },
  { returnDocument: "after" }
);
if (!product) throw new ConflictError("esgotado"); // ninguém decrementou
await db.orders.insertOne({ productId: 42, userId: 1001 });

// (c) otimista: a versão entra no filtro
const updated = await db.products.findOneAndUpdate(
  { _id: 42, version: 7 },
  { $inc: { stock: -1, version: 1 } },
  { returnDocument: "after" }
);
if (!updated) { /* conflito de versão: reler e retry ou 409 */ }

// (a) não existe FOR UPDATE no Mongo: o equivalente é transação multi-documento
// (ver ../select_for_update), mas para um documento só o update atômico acima resolve.
```

### Quando usar cada um

- **Update atômico condicional.** O padrão para decremento simples: estoque, vagas, créditos.
- **Pessimista.** Quando a decisão envolve ler vários campos ou linhas e calcular algo.
- **Otimista.** Quando conflito é raro e esperar lock custaria caro: edição de documento, perfil.

**Frase de entrevista:**

> "O problema é check-then-act; a correção é mover a condição para dentro da operação de escrita ou travar a linha antes de decidir. Nunca confiar na leitura que a aplicação fez."

## MySQL: isolamento não é lock

O mesmo cenário, agora a fundo no MySQL/InnoDB, para responder à pergunta que todo mundo faz em seguida: "mas eu já uso transação com `REPEATABLE READ`, por que ainda quebra?"

**A ideia que fica:** isolamento não é lock: travar antes de decidir.

### O que o isolamento garante, e o que não garante

No InnoDB, o padrão é `REPEATABLE READ`, mas um `SELECT` comum é uma leitura consistente sem lock: ele lê de um snapshot e não impede ninguém de modificar a linha depois. Isolamento define o que a sua transação enxerga; não significa "ninguém mexe no que eu li". As duas transações leem 1, a segunda relê 1 depois do commit da primeira (o snapshot dela não mudou) e grava assim mesmo: o estoque termina em -1 ([`mysql/02_transaction_is_not_a_lock.sql`](./mysql/02_transaction_is_not_a_lock.sql)).

No PostgreSQL o padrão é `READ COMMITTED`, e o resultado é o mesmo. Em `REPEATABLE READ` ele também não trava a leitura, mas quem grava depois recebe `40001` ([`postgresql/02_transaction_is_not_a_lock.sql`](./postgresql/02_transaction_is_not_a_lock.sql)). No MongoDB, a escrita de quem leu um snapshot vencido recebe `WriteConflict` ([`mongodb/02_transaction_write_conflict.js`](./mongodb/02_transaction_write_conflict.js)). Nos dois casos a transação não trava nada: detecta o conflito e manda repetir.

Se a operação é "ler, verificar uma condição e modificar", você precisa de uma *locking read*: `SELECT ... FOR UPDATE`. A segunda transação espera a primeira dar commit ou rollback e só então decide, já enxergando o estoque atualizado. O modelo mental é travar antes de decidir, em vez de ler, decidir e torcer:

```mermaid
flowchart LR
    A["1 · LOCK + READ<br/>SELECT ... FOR UPDATE"] --> B["2 · CHECK<br/>a aplicação decide<br/>com a linha travada"]
    B --> C["3 · UPDATE<br/>grava a decisão"]
    C --> D["4 · COMMIT<br/>libera o lock"]
```

- **Para decremento simples, nem precisa ler.** O `UPDATE ... WHERE stock > 0` atômico resolve e costuma ser melhor: menos tempo segurando lock.
- **`FOR UPDATE` não trava a tabela inteira, desde que a condição use um índice.** No InnoDB o lock é de linha (registro do índice), mas o alcance exato depende do índice e da condição: consulta por faixa pega *gap locks* e *next-key locks*, e sem índice na condição a consulta que devolve 2 linhas travou as 8 da tabela ([`mysql/07_lock_scope.sql`](../select_for_update/mysql/07_lock_scope.sql)). Entender concorrência no MySQL exige entender os índices da query.

### Lock resolve um problema e cria outro: deadlock

Duas transações travando linhas em ordem inversa esperam uma à outra; o InnoDB detecta e mata uma. Aplicação em produção precisa estar pronta para retry da transação. Ver [`deadlocks`](../deadlocks).

**A pergunta certa.** Não é "qual nível de isolamento uso?", e sim: "o que acontece se duas transações executarem exatamente estas instruções ao mesmo tempo?"

### Em código

O SQL abaixo é MySQL; no PostgreSQL o SQL é idêntico, trocando `START TRANSACTION` por `BEGIN`. O que muda é o que acontece depois de um erro no meio da transação: o MySQL desfaz só o comando e a transação continua aberta; o PostgreSQL aborta a transação inteira, e o `COMMIT` responde `ROLLBACK` ([`mysql/06_check_constraint.sql`](./mysql/06_check_constraint.sql), [`postgresql/06_check_constraint.sql`](./postgresql/06_check_constraint.sql)).

```sql
-- Locking read: a decisão acontece com a linha travada
START TRANSACTION;
SELECT stock FROM products WHERE id = 10 FOR UPDATE;
-- aplicação: stock > 0 ? continua : ROLLBACK + 409
UPDATE products SET stock = stock - 1 WHERE id = 10;
INSERT INTO orders (product_id, user_id) VALUES (10, 1001);
COMMIT;

-- Alternativa atômica, sem leitura prévia
START TRANSACTION;
UPDATE products SET stock = stock - 1 WHERE id = 10 AND stock > 0;
-- affected_rows = 1 → cria o pedido; = 0 → ROLLBACK + 409
INSERT INTO orders (product_id, user_id) VALUES (10, 1001);
COMMIT;
```

MongoDB:

```js
// O equivalente ao "locking read" para um documento é não separar
// leitura e escrita: filtro + $inc numa operação atômica só.
const res = await db.products.findOneAndUpdate(
  { _id: 10, stock: { $gt: 0 } },
  { $inc: { stock: -1 } },
  { returnDocument: "after" }
);
if (!res) throw new ConflictError("esgotado");
await db.orders.insertOne({ productId: 10, userId: 1001 });

// Se estoque e pedido precisam ser tudo-ou-nada (dois documentos),
// aí sim transação — e o conflito aparece como erro transitório com retry:
await session.withTransaction(async () => {
  const p = await db.products.findOne({ _id: 10 }, { session });
  if (!p || p.stock <= 0) throw new ConflictError("esgotado");
  await db.products.updateOne({ _id: 10 }, { $inc: { stock: -1 } }, { session });
  await db.orders.insertOne({ productId: 10, userId: 1001 }, { session });
});
```

> Complemento, medido em [`mongodb/02_transaction_write_conflict.js`](./mongodb/02_transaction_write_conflict.js): o erro transitório é o `WriteConflict` (112), recebido pela escrita de quem leu um snapshot vencido. Com 20 compradores: 1 "vendido", 19 "esgotado", 39 tentativas.

**Armadilha.** Envolver o código ingênuo numa transação e achar que resolveu. Transação dá atomicidade (tudo ou nada), não exclusão mútua sobre a sua decisão. Onde a transação sozinha segura a venda dupla (`REPEATABLE READ` do PostgreSQL, MongoDB), é por detectar o conflito e mandar repetir: o retry passa a ser obrigatório.

**Frase de entrevista:**

> "`REPEATABLE READ` me dá um snapshot consistente, mas não trava a linha; para decidir com base no valor lido eu preciso de `SELECT ... FOR UPDATE` ou de um update condicional atômico."

## Casar a ferramenta com o padrão de contenção

Não existe "a" solução; existe a ferramenta certa para cada forma de disputa. O que cabe a este tema:

| Quando | Use |
| --- | --- |
| Conflito raro (edição de documento) | Versão otimista: o update só passa se a versão for a esperada; zero linhas = conflito |

**O lost update clássico.** Duas transações leem `quantity = 10`, as duas gravam 9, e um decremento some, mesmo com `CHECK (quantity >= 0)` na tabela: o valor gravado é válido e o `CHECK` aceita. Constraint de valor não protege decisão baseada em leitura. O que o `CHECK` barra é o estoque negativo quando a escrita é relativa (`stock = stock - 1`): a venda a mais vira erro, `23514` no PostgreSQL, `3819` no MySQL e `121` no validator do MongoDB ([`postgresql/06_check_constraint.sql`](./postgresql/06_check_constraint.sql), [`mysql/06_check_constraint.sql`](./mysql/06_check_constraint.sql), [`mongodb/06_schema_validation.js`](./mongodb/06_schema_validation.js)).

```sql
-- 5) Otimista com versão
UPDATE documents SET title = $1, version = version + 1
WHERE id = $2 AND version = $3;  -- 0 linhas = conflito
```

```js
// 5) Otimista com versão → versão no filtro do update
await db.documents.findOneAndUpdate(
  { _id: id, version: expected },
  { $set: { title }, $inc: { version: 1 } }
); // null = conflito
```

### O mapa que fica

Dos oito formatos de problema do [mapa do assunto](../README.md), os deste tema, com a ferramenta de cada um em SQL e em MongoDB:

| Padrão do problema | SQL | MongoDB |
| --- | --- | --- |
| Decrementar recurso (estoque, vaga, crédito) | `UPDATE ... WHERE stock > 0` + linhas afetadas | `findOneAndUpdate({stock: {$gt: 0}}, {$inc: {stock: -1}})` |
| Ler, decidir e escrever na mesma linha | `SELECT ... FOR UPDATE` em transação curta | update condicional; transação se forem vários docs |
| Conflito raro (edição) | coluna `version` no `WHERE` | `version` no filtro do update |

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos usam `products (id, name, stock)` e `orders (id, product_id, user_id)`, com o produto 42. Cada arquivo roda duas sessões na ordem marcada (`-- @A`, `-- @B`) e depois repete a disputa com 20 conexões simultâneas, conferindo o resultado.

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 |
| --- | --- | --- | --- |
| Código ingênuo, último item | 16 a 20 "vendido", estoque negativo | 20 "vendido", estoque negativo | 19 a 20 "vendido", estoque negativo |
| O mesmo código dentro de uma transação, nível padrão | `READ COMMITTED`: vende duas vezes, estoque -1 | `REPEATABLE READ`: vende duas vezes, estoque -1; 20 de 20 em paralelo | A escrita de quem leu um snapshot vencido recebe `WriteConflict` (112): 1 "vendido", 19 "esgotado", 39 tentativas |
| Transação em `REPEATABLE READ` | Quem grava depois recebe `40001` e repete | Não detecta nada (linha acima) | (o snapshot da transação já é esse comportamento) |
| Lock pessimista | 1 "vendido", 19 "esgotado", nenhum erro | Igual | Ver [`concurrency_control`](../concurrency_control) |
| Update atômico condicional, 5 itens | 5 "vendido", 15 "esgotado", nenhum erro, nenhuma repetição | Igual | Igual (`findOneAndUpdate` devolve `null` para quem perdeu) |
| Otimista, 5 itens, uma tentativa | 1 venda, 4 itens sobram | Igual | Igual |
| Otimista, 5 itens, com retry | 5 vendas, 40 a 72 tentativas | 5 vendas, 105 tentativas | 5 vendas, 87 a 105 tentativas |
| Guarda de valor | `CHECK`: erro `23514` | `CHECK`: erro `3819`; coluna `UNSIGNED`: erro `1690` | Validator `$jsonSchema`: erro `121` |
| Erro no meio da transação | Aborta a transação inteira; o `COMMIT` responde `ROLLBACK` | Desfaz só o comando; a transação continua aberta | O `WriteConflict` aborta a transação no servidor (ver [`deadlocks`](../deadlocks)) |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| Check-then-act | Dois pedidos para um item, estoque -1 | [`01_check_then_act.sql`](./postgresql/01_check_then_act.sql) | [`01_check_then_act.sql`](./mysql/01_check_then_act.sql) | [`01_check_then_act.js`](./mongodb/01_check_then_act.js) |
| Transação não é lock | O que a transação sozinha faz pelo código ingênuo em cada banco | [`02_transaction_is_not_a_lock.sql`](./postgresql/02_transaction_is_not_a_lock.sql) | [`02_transaction_is_not_a_lock.sql`](./mysql/02_transaction_is_not_a_lock.sql) | [`02_transaction_write_conflict.js`](./mongodb/02_transaction_write_conflict.js) |
| Lock pessimista | O segundo espera, relê 0 e recusa | [`03_pessimistic_lock.sql`](./postgresql/03_pessimistic_lock.sql) | [`03_pessimistic_lock.sql`](./mysql/03_pessimistic_lock.sql) | (ver [`concurrency_control`](../concurrency_control)) |
| Update atômico condicional | A condição dentro da escrita: 0 linhas = esgotado | [`04_atomic_conditional_update.sql`](./postgresql/04_atomic_conditional_update.sql) | [`04_atomic_conditional_update.sql`](./mysql/04_atomic_conditional_update.sql) | [`04_atomic_conditional_update.js`](./mongodb/04_atomic_conditional_update.js) |
| Lock otimista | Conflito não é "esgotado"; sem retry, sobra estoque | [`05_optimistic_lock.sql`](./postgresql/05_optimistic_lock.sql) | [`05_optimistic_lock.sql`](./mysql/05_optimistic_lock.sql) | [`05_optimistic_lock.js`](./mongodb/05_optimistic_lock.js) |
| Guarda de valor | O que o `CHECK` segura e o que não segura | [`06_check_constraint.sql`](./postgresql/06_check_constraint.sql) | [`06_check_constraint.sql`](./mysql/06_check_constraint.sql) | [`06_schema_validation.js`](./mongodb/06_schema_validation.js) |

```bash
tools/run src/race_conditions/last_item_problem/postgresql/04_atomic_conditional_update.sql
tools/verify src/race_conditions/last_item_problem      # todos, com conferência
```

Trecho da saída real do update atômico condicional no PostgreSQL (linhas de `BEGIN` e `INSERT` omitidas):

```text
[A] UPDATE products SET stock = stock - 1 WHERE id = 42 AND stock > 0
    UPDATE 1
    ✔ 1 linha(s), como esperado
[B] UPDATE products SET stock = stock - 1 WHERE id = 42 AND stock > 0
    ✔ bloqueada, esperando lock
[A] COMMIT
    COMMIT
[B] ↳ acordou: UPDATE products SET stock = stock - 1 WHERE id = 42 AND stock > 0
    UPDATE 0
    ✔ 0 linha(s), como esperado
[paralelo x20] SELECT buy_atomic(42, 1001)
    20 sem erro, 0 com erro, em 0.16s
    respostas: 5 x sold, 15 x sold_out
```

O tempo é da máquina de teste, sob carga de outros processos; serve para ordem de grandeza.

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30. Os 17 exemplos da pasta passam em `tools/verify src/race_conditions/last_item_problem`.
