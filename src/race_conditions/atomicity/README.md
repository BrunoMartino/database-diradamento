# Atomicidade — Race conditions

## Intenção

*Fazer um conjunto de escritas valer inteiro ou não valer nada, e decidir, para cada tipo de dado, se a falha de uma parte deve derrubar o todo.*

---

## Regra de conduta

### O que fazer

- Faça todas as queries em uma transação (tx) terem sucesso; caso uma falhe, a transação deve fazer rollback.
- Demais tipos de dados sendo transacionados podem ser feitos em lotes, onde nem sempre queremos que a falha de um mate o lote todo. Nesse caso, falhe imediatamente o item com mais de 3 tentativas em erro, armazene o log desse erro e continue para o próximo item do batch, respondendo ao final quantos no lote, quantos sucessos, quantas falhas e o log de cada falha.
- Mantenha cada item do lote tudo-ou-nada: se o item são duas escritas e a segunda falha, a primeira é desfeita ([`postgresql/03_batch_partial_failure.sql`](./postgresql/03_batch_partial_failure.sql)).

### Como fazer

- **Tudo ou nada.** Abra a transação e, em qualquer erro, dê `ROLLBACK`. No MySQL isso é obrigação da aplicação: o erro desfaz só o comando que falhou, e um `COMMIT` em seguida grava a metade; no PostgreSQL e no MongoDB o erro já aborta a transação inteira ([`mysql/02_error_inside_transaction.sql`](./mysql/02_error_inside_transaction.sql)).
- **Falha que não é erro.** Confira as linhas afetadas: um `UPDATE` que não encontra a linha afeta 0 linhas (`matchedCount` 0 no MongoDB) e não devolve erro. Trate como falha e dê `ROLLBACK` ([`postgresql/01_transfer_all_or_nothing.sql`](./postgresql/01_transfer_all_or_nothing.sql)).
- **Lote com falha parcial.** Dê a cada tentativa um ponto de volta, para o que ela gravou ser desfeito antes da próxima: no PostgreSQL, um bloco `BEGIN ... EXCEPTION` (savepoint implícito); no MySQL, um `SAVEPOINT` e um handler que volta a ele. No MongoDB não existe savepoint: use um documento por item (atômico sozinho) ou uma transação por tentativa.
- **Log e resposta.** Grave uma linha de log por item que falhou, com a posição, as tentativas, o código e a mensagem do último erro, e devolva o total, os sucessos e as falhas ([`mysql/03_batch_partial_failure.sql`](./mysql/03_batch_partial_failure.sql)).

A tentativa de um item do lote no PostgreSQL, de [`postgresql/03_batch_partial_failure.sql`](./postgresql/03_batch_partial_failure.sql):

```sql
BEGIN  -- savepoint implícito: se a tentativa falhar, o que ela gravou é desfeito
    IF v_attempt <= item.fail_first THEN
        RAISE EXCEPTION 'falha transitória simulada';
    END IF;
    INSERT INTO contacts (email, name) VALUES (item.email, item.name);
    INSERT INTO contact_tags (email, tag) VALUES (item.email, item.tag);
    v_done := true;
EXCEPTION WHEN OTHERS THEN
    v_sqlstate := SQLSTATE;
    v_message := SQLERRM;
END;
```

No MySQL, o começo da tentativa, de [`mysql/03_batch_partial_failure.sql`](./mysql/03_batch_partial_failure.sql) (os dois `INSERT` do item vêm em seguida, dentro do mesmo bloco):

```sql
SAVEPOINT item_attempt;
BEGIN
    -- em qualquer erro: guarda o erro, desfaz o que a tentativa gravou e sai do bloco
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, v_message = MESSAGE_TEXT;
        ROLLBACK TO SAVEPOINT item_attempt;
    END;
```

No MongoDB, de [`mongodb/03_batch_partial_failure.js`](./mongodb/03_batch_partial_failure.js):

```js
while (attempts < MAX_ATTEMPTS) {
  attempts += 1;
  try {
    if (attempts <= failFirst) throw Object.assign(new Error("falha transitória simulada"), { code: "simulada" });
    db.contacts.insertOne(contact); // um documento: atômico sozinho
    lastError = null;
    break;
  } catch (error) {
    lastError = error;
  }
}
```

### Quando fazer

- Tudo ou nada: principalmente em transações que envolvem movimentação de itens no estoque, cargas, dinheiro e documentos fiscais e contábeis.
- Lote com falha parcial: nos demais tipos de dados sendo transacionados, quando não queremos que a falha de um mate o lote todo.
- Conte com a nova tentativa só para erro transitório. Nos exemplos, os itens 2 e 4 gastaram as 3 tentativas com o mesmo erro de constraint, e o item 5, que simula uma falha transitória, entrou na terceira ([`postgresql/03_batch_partial_failure.sql`](./postgresql/03_batch_partial_failure.sql)).

### Quando pedir autorização ao desenvolvedor

- Quando uma feature não deixa esse tipo de importância explícito, pergunte ao desenvolvedor qual nível de atomicidade ele precisa nessa query.
- Antes de tratar como lote com falha parcial uma operação que envolve estoque, cargas, dinheiro ou documentos fiscais e contábeis.
- Antes de trocar o nível de atomicidade de uma operação que já existe: quebrar uma transação em lote, ou juntar um lote numa transação só.
- No que este tema não define, vale a regra geral do repositório: o que não estiver definido, de forma implícita ou explícita, na documentação da feature se pergunta ao desenvolvedor.

---

## Sobre a atomicidade

Todas as queries em uma transação (tx) devem ter sucesso, e caso uma falhe, a transação deve fazer rollback. No MySQL esse rollback é da aplicação: o erro desfaz só o comando que falhou, e um `COMMIT` em seguida grava a metade ([`mysql/02_error_inside_transaction.sql`](./mysql/02_error_inside_transaction.sql)). No PostgreSQL e no MongoDB o erro já aborta a transação inteira.

Isso se aplica principalmente em transações que envolvem movimentação de itens no estoque, cargas, dinheiro e documentos fiscais e contábeis.

Demais tipos de dados sendo transacionados podem ser feitos em lotes, onde nem sempre queremos que a falha de um mate o lote todo. Quando isso acontecer, ele deve falhar imediatamente o item com mais de 3 tentativas em erro, armazenar o log desse erro e continuar para o próximo item do batch, respondendo ao final quantos no lote, quantos sucessos, quantas falhas e o log de cada falha.

> Complemento, medido em [`postgresql/03_batch_partial_failure.sql`](./postgresql/03_batch_partial_failure.sql): nos exemplos, cada item do lote tem até 3 tentativas. Os dois itens que falharam foram para o log com 3 tentativas registradas, e o lote respondeu 6 itens, 4 sucessos e 2 falhas.

Quando uma feature não deixa esse tipo de importância explícito, o agente deve perguntar ao desenvolvedor qual nível de atomicidade ele precisa nessa query.

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos fazem, nos três bancos, uma transferência em que a segunda escrita falha e um lote de 6 itens com itens ruins no meio, e conferem o que ficou gravado.

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 |
| --- | --- | --- | --- |
| O que é atômico sem transação explícita | Um comando, mesmo alterando várias linhas | Um comando, mesmo alterando várias linhas | A escrita de **um** documento. `insertMany` não é |
| Erro num comando no meio da transação | Aborta a transação inteira. Qualquer comando seguinte recebe `25P02` | Desfaz **só o comando**. A transação continua aberta, com o que veio antes | Aborta a transação no servidor. Qualquer operação seguinte recebe `NoSuchTransaction` (251) |
| A aplicação ignora o erro e manda `COMMIT` | O banco responde `ROLLBACK`: nada é gravado | O banco aceita: o crédito fica sem o débito (total de 150 para 230) | O commit falha com 251: nada é gravado |
| Erros que desfazem a transação inteira | Todos | Deadlock (`1213`). Constraint (`3819`, `1062`) e lock wait timeout (`1205`) desfazem só o comando | Todos |
| Falha que não é erro | `UPDATE` afeta 0 linhas | `UPDATE` afeta 0 linhas | `matchedCount` 0 |
| 20 transferências simultâneas de 10, de uma conta com 50 | 5 entraram, 15 × `23514`, total intacto | 5 entraram, 15 × `3819`, total intacto | 5 entraram, 15 × 121, total intacto |
| Lote ingênuo, sem tratamento | O item 2 falha e o lote inteiro é desfeito: 0 contatos | O item 4 fica pela metade: o contato entra sem a etiqueta, sem erro para ninguém | `insertMany` padrão (`ordered: true`) para no primeiro erro; os anteriores ficam, os seguintes nem são tentados |
| Como se escreve o lote com falha parcial | Um bloco `BEGIN ... EXCEPTION` por tentativa (savepoint implícito do PL/pgSQL) | Um `SAVEPOINT` por tentativa e um handler que volta a ele | Um documento por item (atômico sozinho) ou uma transação por tentativa. Não existe savepoint |
| Lote nativo, sem retry | — | — | `insertMany(..., { ordered: false })`: entram os válidos e o erro lista o índice e o código de cada falha |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| Transferência tudo-ou-nada | A falha no meio desfaz o que já tinha sido gravado; com 20 simultâneas o total não muda | [`01_transfer_all_or_nothing.sql`](./postgresql/01_transfer_all_or_nothing.sql) | [`01_transfer_all_or_nothing.sql`](./mysql/01_transfer_all_or_nothing.sql) | [`01_transfer_all_or_nothing.js`](./mongodb/01_transfer_all_or_nothing.js) |
| Erro dentro da transação | O que sobra da transação depois do erro, e o que acontece se a aplicação commitar mesmo assim | [`02_error_inside_transaction.sql`](./postgresql/02_error_inside_transaction.sql) | [`02_error_inside_transaction.sql`](./mysql/02_error_inside_transaction.sql) | [`02_error_inside_transaction.js`](./mongodb/02_error_inside_transaction.js) |
| Lote com falha parcial | 3 tentativas por item, log do erro, lote segue, resumo no fim | [`03_batch_partial_failure.sql`](./postgresql/03_batch_partial_failure.sql) | [`03_batch_partial_failure.sql`](./mysql/03_batch_partial_failure.sql) | [`03_batch_partial_failure.js`](./mongodb/03_batch_partial_failure.js) |

```bash
tools/run src/race_conditions/atomicity/mysql/02_error_inside_transaction.sql
tools/verify src/race_conditions/atomicity      # todos, com conferência
```

A resposta do lote no PostgreSQL, com 6 itens (três válidos, um com e-mail repetido, um com etiqueta inválida e um que falha duas vezes antes de entrar):

```text
[app] SELECT total, succeeded, failed FROM run_contact_import(1)
    total | succeeded | failed
    ------+-----------+-------
    6     | 4         | 2
    (1 linha)
[app] SELECT position, attempts, sqlstate, message FROM contact_import_errors WHERE batch_id = 1 ORDER BY position
    position | attempts | sqlstate | message
    ---------+----------+----------+---------------------------------------------------------------------------------------
    2        | 3        | 23505    | duplicate key value violates unique constraint "contacts_pkey"
    4        | 3        | 23514    | new row for relation "contact_tags" violates check constraint "contact_tags_tag_check"
    (2 linhas)
```

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30. Os 9 exemplos da pasta passam em `tools/verify src/race_conditions/atomicity`.
