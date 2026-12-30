# Chave única e concorrência — Race conditions

## Intenção

*Usar a constraint de unicidade (chave primária ou `UNIQUE`) como árbitro de uma disputa entre requisições concorrentes: o banco entrega um vencedor e, para todos os outros, um erro que a aplicação sabe tratar.*

---

## Regra de conduta

### O que fazer

- Use a constraint `UNIQUE` (ou a primary key) como ferramenta de integridade e de concurrency: mesmo sem lock nenhum, o index único já serializa a disputa pela chave e entrega tanto um vencedor como um erro tratável.
- Trate o erro de quem perde: a conexão que chega depois toma um erro de duplicate key e é forçada a um retry.
- Não confira com `SELECT` se a chave está livre antes de inserir: a tx2 leu 0 linhas para o id que a tx1 tinha inserido sem commitar e, mesmo assim, não pôde inserir. Quem decide é a constraint ([`postgresql/02_uncommitted_key.sql`](./postgresql/02_uncommitted_key.sql)).

### Como fazer

- Reconheça o erro pelo código do banco: SQLSTATE `23505` no PostgreSQL, errno `1062` no MySQL, código `11000` no MongoDB. No retry, calcule a chave de novo e insira outra vez. Trecho de [`postgresql/01_committed_key.sql`](./postgresql/01_committed_key.sql) (o mesmo retry está em [`mysql/01_committed_key.sql`](./mysql/01_committed_key.sql) e [`mongodb/01_committed_key.js`](./mongodb/01_committed_key.js)):

  ```sql
      LOOP
          v_attempts := v_attempts + 1;
          SELECT coalesce(max(id), 0) + 1 INTO v_id FROM tickets;
          PERFORM pg_sleep(0.01);  -- a aplicação trabalhando entre calcular e inserir
          BEGIN
              INSERT INTO tickets (id, owner) VALUES (v_id, p_owner);
              INSERT INTO ticket_attempts VALUES (v_id, v_attempts);
              RETURN v_id;
          EXCEPTION WHEN unique_violation THEN
              NULL;  -- alguém pegou esse id primeiro: volta e calcula de novo
          END;
      END LOOP;
  ```

- **PostgreSQL:** dentro de uma transação, o `23505` aborta a tx inteira, que só aceita `ROLLBACK`: desfaça e repita ([`postgresql/02_uncommitted_key.sql`](./postgresql/02_uncommitted_key.sql)). **MySQL:** só o `INSERT` que falhou é desfeito e a tx continua aberta ([`mysql/02_uncommitted_key.sql`](./mysql/02_uncommitted_key.sql)).
- **MySQL:** trate também o deadlock (`1213`) com retry. Com cinco tx na fila da mesma chave e rollback da primeira, uma inseriu e quatro receberam `1213` ([`mysql/02_uncommitted_key.sql`](./mysql/02_uncommitted_key.sql)).
- **MongoDB:** dentro de uma transação, quem perde não espera: recebe `WriteConflict` (112) com o rótulo `TransientTransactionError`. Repita a transação inteira; na repetição, com a chave já commitada, vem o `11000` ([`mongodb/02_uncommitted_key.js`](./mongodb/02_uncommitted_key.js)).
- Para inserir sem erro quando a chave já existe: `ON CONFLICT DO NOTHING` no PostgreSQL, `ON DUPLICATE KEY UPDATE col = col` no MySQL, `updateOne` com `upsert: true` e `$setOnInsert` no MongoDB ([`04_unique_column`](./postgresql/04_unique_column.sql)).

### Quando fazer

- Use quando a regra é que só pode existir um registro com aquele valor: o id do ticket, na chave primária ([`01_committed_key`](./postgresql/01_committed_key.sql)), ou o e-mail do cadastro, numa coluna `UNIQUE` ([`04_unique_column`](./postgresql/04_unique_column.sql)).
- Não crie lock para inserts de chaves diferentes: a disputa ocorre por linha e pk, não pela tabela, e chave diferente não causa espera ([`03_different_keys`](./postgresql/03_different_keys.sql)).
- Conte o custo do retry quando todos calculam a mesma chave: 20 clientes calculando o mesmo "próximo id" (`max(id) + 1`) terminaram com 20 ids diferentes ao custo de 202 tentativas no PostgreSQL, 208 no MySQL e 193 no MongoDB numa execução ([`01_committed_key`](./postgresql/01_committed_key.sql)).
- Não segure aberta a tx que inseriu a chave: enquanto ela não commita nem faz rollback, quem tenta a mesma chave fica congelado, sem erro nem sucesso ([`02_uncommitted_key`](./postgresql/02_uncommitted_key.sql)).

### Quando pedir autorização ao desenvolvedor

- Antes de criar uma constraint `UNIQUE` ou um índice único numa tabela que já existe: o que tem de ser único é regra de negócio, e a criação mexe em tabela em uso.
- Antes de decidir o que acontece com o resto da transação quando o insert perde a disputa, desfazer tudo ou seguir: quando a feature não deixa isso explícito, pergunte qual nível de atomicidade ela precisa ([`atomicity`](../atomicity)).
- Antes de trocar o erro pela forma sem erro (`ON CONFLICT DO NOTHING`, `ON DUPLICATE KEY UPDATE`, upsert): quem perde deixa de receber erro e passa a afetar 0 linhas, e o que responder nesse caso é decisão da feature.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## Sobre a chave única sob concorrência

Não é possível dentro de um banco relacional que uma primary key seja duplicada por duas requisições concorrentes, mesmo que ambas escrevessem ao mesmo tempo no mesmo milissegundo.

Para isso leve em conta 2 usuários conectados com TCP e os cenários abaixo.

### 1. Chave já commitada

Se uma conexão insere o id 1, fora de tx, com sucesso imediato, a segunda conexão, ao tentar inserir o mesmo id 1, vai tomar um erro 409 com duplicate key imediatamente e ser forçada a um retry que vai criar como id 2. No banco, o erro de duplicate key é o SQLSTATE `23505` no PostgreSQL, o errno `1062` no MySQL e o código `11000` no MongoDB ([`postgresql/01_committed_key.sql`](./postgresql/01_committed_key.sql), [`mysql/01_committed_key.sql`](./mysql/01_committed_key.sql), [`mongodb/01_committed_key.js`](./mongodb/01_committed_key.js)).

> Complemento, medido nos mesmos três arquivos: com 20 conexões inserindo o mesmo id no mesmo instante, nos três bancos uma inseriu e 19 receberam o erro.

### 2. Escrita não commitada e invisível

As duas abrem tx, uma insere o id 2 sem commit, e pelo padrão do banco (`READ COMMITTED` no PostgreSQL, `REPEATABLE READ` no MySQL: [`06_level_per_transaction.sql`](../isolation/mysql/06_level_per_transaction.sql)) ambas enxergam o próprio insert. A outra tx também não vai conseguir enxergar a mudança da tx1; se conseguisse, seria um antipadrão dirty read.

Com ambas as txs abertas, tx1 insere id = 2 e não commita, tx2 tenta inserir o mesmo id = 2 e, embora ambas não se vejam, o PostgreSQL vai congelar a tx2, sem retornar erro ou sucesso, aguardando que tx1 commite ou faça rollback. Quando tx1 finalizar, ele acorda e libera tx2, seja para devolver um erro de duplicate key ou o sucesso na gravação ([`postgresql/02_uncommitted_key.sql`](./postgresql/02_uncommitted_key.sql)).

No MySQL é igual com uma tx esperando; com cinco na fila e rollback da primeira, uma insere e quatro recebem deadlock (`1213`) no lugar do duplicate key ([`mysql/02_uncommitted_key.sql`](./mysql/02_uncommitted_key.sql)). No MongoDB, uma escrita fora de transação espera do mesmo jeito, e uma segunda transação não espera: recebe `WriteConflict` (112) na hora ([`mongodb/02_uncommitted_key.js`](./mongodb/02_uncommitted_key.js)).

### 3. Chave diferente não causa espera

Duas txs podem inserir valores na tabela sem bloqueio, a disputa por padrão ocorreria somente se fosse pela mesma primary key. Assim, se tx1 inserir id = 4 e tx2 inserir id = 3, ambas vão ser corretamente commitadas: a disputa ocorre por linha e pk, não pela tabela.

### Explicação

Constraint `UNIQUE` é tanto uma ferramenta de integridade como de concurrency, porque obrigatoriamente causa uma serialização de PK e entrega tanto um vencedor como um erro tratável por ela.

Unicidade sobre concorrência: mesmo sem lock nenhum, o index único já serializa a disputa pela chave primária e resolve com commit/rollback quem chega primeiro.

> Complemento, medido em [`postgresql/04_unique_column.sql`](./postgresql/04_unique_column.sql), [`mysql/04_unique_column.sql`](./mysql/04_unique_column.sql) e [`mongodb/04_unique_column.js`](./mongodb/04_unique_column.js): a mesma serialização vale para qualquer índice único, não só para a chave primária.

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos repetem os três cenários na tabela `tickets (id, owner)`, com `id` como chave primária, e a mesma disputa numa coluna `UNIQUE` (`signups.email`): primeiro com duas ou três sessões na ordem marcada, depois com várias conexões simultâneas.

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 |
| --- | --- | --- | --- |
| Mesma chave, já commitada | Erro na hora: SQLSTATE `23505` (`unique_violation`) | Erro na hora: errno `1062` (SQLSTATE `23000`) | Erro na hora: código `11000` (`DuplicateKey`, mensagem `E11000`) |
| 20 inserts simultâneos da mesma chave | 1 inseriu, 19 × `23505` | 1 inseriu, 19 × `1062` | 1 inseriu, 19 × `11000` |
| Mesma chave, inserida e não commitada por outra transação | Espera. Commit da primeira: `23505`. Rollback: sucesso | Espera. Commit da primeira: `1062`. Rollback: sucesso | Escrita **fora** de transação: espera. Commit: `11000`. Abort: sucesso. Escrita **dentro** de outra transação: não espera, recebe `WriteConflict` (112) na hora |
| O que a segunda espera | O fim da transação da primeira (`ShareLock` em `transactionid`) | Lock compartilhado no registro (`S,REC_NOT_GAP`) | O fim da transação da primeira (o mecanismo interno não foi inspecionado) |
| Cinco na fila da mesma chave e a primeira dá rollback | 1 inseriu, 4 × `23505` | 1 inseriu, 4 × **`1213` (deadlock)** | Cinco escritas fora de transação: 1 inseriu, 4 × `11000` |
| Depois do erro, dentro de uma transação | A transação inteira fica abortada: só aceita `ROLLBACK` | Só o `INSERT` é desfeito; a transação continua aberta | A transação é abortada |
| Chaves diferentes ao mesmo tempo | Não esperam | Não esperam | Não esperam, nem dentro de transação |
| Inserir sem erro quando a chave já existe | `ON CONFLICT DO NOTHING` | `ON DUPLICATE KEY UPDATE col = col` | `updateOne` com `upsert: true` e `$setOnInsert` |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| Chave já commitada | O segundo insert recebe chave duplicada na hora; com retry, 20 clientes ficam com 20 ids diferentes | [`01_committed_key.sql`](./postgresql/01_committed_key.sql) | [`01_committed_key.sql`](./mysql/01_committed_key.sql) | [`01_committed_key.js`](./mongodb/01_committed_key.js) |
| Escrita não commitada e invisível | O segundo insert da mesma chave congela até a primeira transação terminar: commit dá erro, rollback dá sucesso | [`02_uncommitted_key.sql`](./postgresql/02_uncommitted_key.sql) | [`02_uncommitted_key.sql`](./mysql/02_uncommitted_key.sql) | [`02_uncommitted_key.js`](./mongodb/02_uncommitted_key.js) |
| Chaves diferentes | Ninguém espera: a disputa é pela chave, não pela tabela | [`03_different_keys.sql`](./postgresql/03_different_keys.sql) | [`03_different_keys.sql`](./mysql/03_different_keys.sql) | [`03_different_keys.js`](./mongodb/03_different_keys.js) |
| `UNIQUE` fora da chave primária | A mesma serialização vale para qualquer índice único, e existe a forma sem erro | [`04_unique_column.sql`](./postgresql/04_unique_column.sql) | [`04_unique_column.sql`](./mysql/04_unique_column.sql) | [`04_unique_column.js`](./mongodb/04_unique_column.js) |

```bash
tools/run src/race_conditions/unique_key_concurrency/postgresql/02_uncommitted_key.sql
tools/verify src/race_conditions/unique_key_concurrency      # todos, com conferência
```

Trecho da saída real do cenário 2 no PostgreSQL, a partir do insert da segunda transação:

```text
[B] INSERT INTO tickets (id, owner) VALUES (2, 'bia')
    ✔ bloqueada, esperando lock
[monitor] SELECT locktype, mode, granted FROM pg_locks WHERE NOT granted
    locktype      | mode      | granted
    --------------+-----------+--------
    transactionid | ShareLock | False
    (1 linha)
[A] COMMIT
    COMMIT
[B] ↳ acordou: INSERT INTO tickets (id, owner) VALUES (2, 'bia')
    ERRO 23505: duplicate key value violates unique constraint "tickets_pkey"
```

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30. Os 12 exemplos da pasta passam em `tools/verify src/race_conditions/unique_key_concurrency`.
