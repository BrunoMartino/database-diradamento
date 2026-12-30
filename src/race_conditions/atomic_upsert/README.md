# Upsert atômico — Race conditions

## Intenção

*Inserir ou atualizar num comando só, sem ler antes: o banco decide se a linha existe, e não sobra janela entre a pergunta e a escrita.*

---

## Regra de conduta

### O que fazer

- **Para contador ou upsert, use o upsert atômico:** um comando só, sem leitura prévia e sem janela de corrida.
- **Para duplicidade, use constraint `UNIQUE` + "não faça nada"**, deixando o banco arbitrar.
- **Não leia antes de gravar.** Constraint de valor não protege decisão baseada em leitura: num contador feito com leitura prévia, 50 visitas simultâneas deram de 13 a 49 erros de chave duplicada e o contador ficou entre 1 e 3 ([`postgresql/01_read_then_write.sql`](./postgresql/01_read_then_write.sql), [`mysql/01_read_then_write.sql`](./mysql/01_read_then_write.sql), [`mongodb/01_read_then_write.js`](./mongodb/01_read_then_write.js)).
- **Garanta o índice único na chave do upsert.** Sem ele, o PostgreSQL recusa o comando (`42P10`), o MySQL só insere e a linha duplica, e o MongoDB duplica o documento sem erro nenhum ([`postgresql/02_on_conflict_do_update.sql`](./postgresql/02_on_conflict_do_update.sql), [`mysql/02_on_duplicate_key_update.sql`](./mysql/02_on_duplicate_key_update.sql), [`mongodb/03_upsert_needs_unique_index.js`](./mongodb/03_upsert_needs_unique_index.js)).
- **No MySQL, não use `REPLACE INTO` como upsert, e prefira `ON DUPLICATE KEY UPDATE col = col` a `INSERT IGNORE`.** `REPLACE` apaga e insere: o contador acumulado voltou a 1, a coluna não informada virou `NULL` e a linha ganhou outro id. `IGNORE` deixou entrar como texto vazio um `NULL` em coluna `NOT NULL`, que sem ele é o erro `1048` ([`mysql/04_replace_trap.sql`](./mysql/04_replace_trap.sql), [`mysql/03_insert_ignore.sql`](./mysql/03_insert_ignore.sql)).

### Como fazer

- **PostgreSQL.** `INSERT ... ON CONFLICT (chave) DO UPDATE`, somando ao valor da própria linha (código em [Em código](#em-código)). `EXCLUDED.coluna` dá os valores que o `INSERT` tentou gravar, e `RETURNING` devolve a linha final ([`postgresql/02_on_conflict_do_update.sql`](./postgresql/02_on_conflict_do_update.sql)).
- **MySQL.** `INSERT ... ON DUPLICATE KEY UPDATE`. Não há `RETURNING`, e "linhas afetadas" vem 1 quando inseriu e 2 quando atualizou: não confira `affected_rows == 1` (as 50 visitas somaram 99). Trecho de [`mysql/02_on_duplicate_key_update.sql`](./mysql/02_on_duplicate_key_update.sql):

  ```sql
  INSERT INTO page_views (page_url, view_count) VALUES ('/home', 1)
  ON DUPLICATE KEY UPDATE view_count = view_count + 1;
  ```

- **MongoDB.** `updateOne` com `upsert: true` e `$inc`, com o `_id` no filtro ou índice único nos campos do filtro (código em [Em código](#em-código)). `$setOnInsert` grava só na criação, e `upsertedCount` e `modifiedCount` dizem se criou ou atualizou ([`mongodb/02_upsert_inc.js`](./mongodb/02_upsert_inc.js)).
- **"Não faça nada se já existe".** No PostgreSQL, `ON CONFLICT (chave) DO NOTHING`: no conflito o `RETURNING` não devolve nada, e para ler a linha que já existia é preciso um `SELECT` em seguida. No MySQL, `ON DUPLICATE KEY UPDATE col = col`; no MongoDB, upsert só com `$setOnInsert` ([`mysql/03_insert_ignore.sql`](./mysql/03_insert_ignore.sql), [`mongodb/03_upsert_needs_unique_index.js`](./mongodb/03_upsert_needs_unique_index.js)). Trecho de [`postgresql/03_on_conflict_do_nothing.sql`](./postgresql/03_on_conflict_do_nothing.sql):

  ```sql
  INSERT INTO subscribers (email, name) VALUES ('ana@example.com', 'Ana')
  ON CONFLICT (email) DO NOTHING RETURNING id;
  ```

- **Erros a tratar.** Sem o "não faça nada", o segundo `INSERT` recebe o erro de chave duplicada, que vira 409: `23505` no PostgreSQL, `1062` no MySQL, `11000` no MongoDB. No PostgreSQL em `REPEATABLE READ`, trate o `40001` repetindo a transação do início ([`postgresql/04_snapshot_isolation.sql`](./postgresql/04_snapshot_isolation.sql)).

### Quando fazer

- **Upsert:** contador ou agregado por chave, quando a linha pode ainda não existir. Com 50 visitas simultâneas numa chave nova, nenhum erro e o contador fechou em 50 nos três bancos ([`postgresql/02_on_conflict_do_update.sql`](./postgresql/02_on_conflict_do_update.sql), [`mysql/02_on_duplicate_key_update.sql`](./mysql/02_on_duplicate_key_update.sql), [`mongodb/02_upsert_inc.js`](./mongodb/02_upsert_inc.js)).
- **`UNIQUE` + "não faça nada":** quando a mesma operação pode chegar repetida e só a primeira vale, como a mesma inscrição duas vezes ou um webhook reenviado. Com 20 requisições simultâneas da mesma inscrição, nenhum erro e 1 linha inserida ([`postgresql/03_on_conflict_do_nothing.sql`](./postgresql/03_on_conflict_do_nothing.sql), [`mysql/03_insert_ignore.sql`](./mysql/03_insert_ignore.sql)).
- **Não use** quando é preciso ler, decidir e escrever na mesma linha: aí a ferramenta é `SELECT ... FOR UPDATE` ([`select_for_update`](../select_for_update)).
- **No MySQL, olhe as chaves únicas da tabela antes.** `ON DUPLICATE KEY UPDATE` dispara para qualquer índice único: o upsert de uma página nova com um `slug` repetido incrementou o contador de outra página ([`mysql/02_on_duplicate_key_update.sql`](./mysql/02_on_duplicate_key_update.sql)).
- **No PostgreSQL em `REPEATABLE READ`, só com retry em volta.** Quando a linha em conflito foi criada depois do snapshot da transação, `DO UPDATE` e `DO NOTHING` falharam com `40001`; no nível padrão isso não aconteceu ([`postgresql/04_snapshot_isolation.sql`](./postgresql/04_snapshot_isolation.sql)).

### Quando pedir autorização ao desenvolvedor

- Antes de criar constraint `UNIQUE` ou índice único numa tabela ou coleção que já tem dados.
- Antes de decidir o que a operação repetida responde: "não faça nada" em silêncio, ou o erro de chave duplicada (409).
- Antes de mudar o nível de isolamento da transação que faz o upsert. Quando não houver descrito de forma implícita ou explícita qual nível de isolamento usar, o ideal é perguntar ao desenvolvedor ([`isolation`](../isolation)).
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## Sobre o upsert atômico

### Casar a ferramenta com o padrão de contenção

Não existe "a" solução; existe a ferramenta certa para cada forma de disputa.

| Quando | Use |
| --- | --- |
| Contador ou upsert | `INSERT ... ON CONFLICT DO UPDATE` no PostgreSQL, `INSERT ... ON DUPLICATE KEY UPDATE` no MySQL ([`mysql/02_on_duplicate_key_update.sql`](./mysql/02_on_duplicate_key_update.sql)): atômico, sem leitura prévia e sem janela de corrida |
| Duplicidade | Constraint `UNIQUE` + `ON CONFLICT DO NOTHING` no PostgreSQL; no MySQL, `UNIQUE` + `ON DUPLICATE KEY UPDATE col = col` ou `INSERT IGNORE` ([`mysql/03_insert_ignore.sql`](./mysql/03_insert_ignore.sql)): deixando o banco arbitrar |

No nível padrão do PostgreSQL o upsert sempre conclui. Em `REPEATABLE READ`, se a linha em conflito foi criada depois do snapshot da transação, tanto `DO UPDATE` quanto `DO NOTHING` recebem `40001`, e a transação tem de ser repetida ([`postgresql/04_snapshot_isolation.sql`](./postgresql/04_snapshot_isolation.sql)).

**O exemplo de partida é o lost update clássico:** duas transações leem `quantity = 10`, as duas gravam 9, e um decremento some, mesmo com `CHECK (quantity >= 0)` na tabela. Constraint de valor não protege decisão baseada em leitura.

> Complemento, medido em [`postgresql/01_read_then_write.sql`](./postgresql/01_read_then_write.sql) e nos arquivos `01` do MySQL e do MongoDB: num contador de visitas feito com leitura prévia, 50 visitas simultâneas numa página nova terminaram com 13 a 49 erros de chave duplicada, conforme o banco e a execução, e o contador ficou entre 1 e 3.

### Em código

O upsert do contador, em SQL:

```sql
-- 6) Upsert atômico (contador)
INSERT INTO page_views (page_url, view_count) VALUES ('/home', 1)
ON CONFLICT (page_url) DO UPDATE
SET view_count = page_views.view_count + 1;
```

E em MongoDB:

```js
// 6) Upsert atômico → updateOne com upsert + $inc / $setOnInsert
await db.pageViews.updateOne(
  { _id: "/home" },
  { $inc: { viewCount: 1 }, $set: { lastViewed: new Date() } },
  { upsert: true }
);
```

Com o `_id` no filtro, a unicidade vem do índice do próprio `_id`. Com filtro em outro campo, o upsert só é seguro com índice único nesse campo: sem ele, upserts simultâneos duplicaram o documento, sem erro nenhum ([`mongodb/03_upsert_needs_unique_index.js`](./mongodb/03_upsert_needs_unique_index.js)).

> Complemento, medido em [`postgresql/02_on_conflict_do_update.sql`](./postgresql/02_on_conflict_do_update.sql), [`mysql/02_on_duplicate_key_update.sql`](./mysql/02_on_duplicate_key_update.sql) e [`mongodb/02_upsert_inc.js`](./mongodb/02_upsert_inc.js): com as mesmas 50 visitas simultâneas numa chave nova, nenhum erro, e o contador fechou em 50 nos três bancos.

A duplicidade, com a constraint única como árbitro:

```sql
-- (a) A melhor quando a regra é unicidade: constraint UNIQUE faz o banco
--     ser o árbitro, sem lock manual. O segundo INSERT recebe 23505 → 409.
ALTER TABLE bookings ADD CONSTRAINT one_per_room_day UNIQUE (room_id, day);
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'eu');
```

No MySQL o segundo `INSERT` recebe o erro `1062` ([`mysql/03_insert_ignore.sql`](./mysql/03_insert_ignore.sql)).

```js
// O equivalente direto da constraint: índice único. É a solução mais forte
// para check-for-absence também no Mongo.
await db.bookings.createIndex({ roomId: 1, day: 1 }, { unique: true });
try {
  await db.bookings.insertOne({ roomId: 1, day: "2027-01-10", guest: "eu" });
} catch (e) {
  if (e.code === 11000) throw new ConflictError("já reservado"); // duplicate key
  throw e;
}
```

> Complemento, medido em [`postgresql/03_on_conflict_do_nothing.sql`](./postgresql/03_on_conflict_do_nothing.sql) e [`mysql/03_insert_ignore.sql`](./mysql/03_insert_ignore.sql): com a constraint `UNIQUE` e o "não faça nada", 20 requisições simultâneas da mesma inscrição terminaram sem erro e com 1 linha inserida.

### O mapa que fica

| Padrão do problema | SQL | MongoDB |
| --- | --- | --- |
| Criar se não existir / unicidade | constraint `UNIQUE` (+ tratar `23505` no PostgreSQL, `1062` no MySQL) | índice único (+ tratar `11000`) |
| Contador / upsert | `INSERT ... ON CONFLICT DO UPDATE` no PostgreSQL, `INSERT ... ON DUPLICATE KEY UPDATE` no MySQL | `updateOne(..., {upsert: true})` com `$inc` e índice único nos campos do filtro |

Race condition nasce quando uma decisão depende de um valor que pode mudar entre a leitura e a escrita. Todas as soluções fazem uma de três coisas:

- Serializar quem decide: lock ou mutex.
- Fundir verificação e escrita numa operação atômica: update condicional, upsert, constraint.
- Detectar o conflito e repetir: versão otimista, `SERIALIZABLE`, deadlock com retry.

Transação e nível de isolamento, sozinhos, não fazem nenhuma das três pela sua decisão. Upsert (`ON CONFLICT`) e constraint `UNIQUE` são da segunda família, junto do update condicional: uma operação atômica só.

### Frase de entrevista

"Eu escolho pela forma da contenção: update condicional para decremento, `FOR UPDATE` para ler-decidir-escrever, `SKIP LOCKED` para fila, advisory lock para coordenação sem linha, `SERIALIZABLE` com retry quando a regra é complexa, e constraint única quando a regra é unicidade."

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos usam `page_views (page_url, view_count)` para o contador e `subscribers (id, email, name)` para a duplicidade, e disparam 50 visitas ou 20 inscrições ao mesmo tempo, em conexões separadas, conferindo erros, linhas afetadas e o valor final.

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 |
| --- | --- | --- | --- |
| Upsert | `INSERT ... ON CONFLICT (chave) DO UPDATE` | `INSERT ... ON DUPLICATE KEY UPDATE` | `updateOne(filtro, update, { upsert: true })` |
| Qual chave decide o conflito | A que o comando cita; tem de ter índice único (senão `42P10`) | Qualquer índice único da tabela; não se escolhe | O filtro; só é seguro com índice único nos campos dele |
| Valores do `INSERT` dentro do `UPDATE` | `EXCLUDED.coluna` | Alias: `VALUES (...) AS new`, depois `new.coluna` | `$setOnInsert` para o que só vale na criação |
| Saber se inseriu ou atualizou | `RETURNING` devolve a linha final | Linhas afetadas: 1 inseriu, 2 atualizou; não há `RETURNING` | `upsertedCount` e `modifiedCount` |
| Leitura prévia + escrita, 50 visitas | 13 a 49 erros `23505`, contador entre 1 e 3 | 33 a 49 erros `1062`, contador em 1 ou 2 | 43 a 49 erros `11000`, contador em 1 ou 2 |
| Upsert, 50 visitas numa chave nova | Nenhum erro, contador em 50 | Nenhum erro, contador em 50; 99 linhas afetadas (1 inserção, 49 atualizações) | Nenhum erro, contador em 50 (1 criação, 49 atualizações) |
| Chave sendo criada por outra transação | O upsert espera e depois atualiza | Igual | — |
| "Não faça nada se já existe" | `ON CONFLICT DO NOTHING` | `INSERT IGNORE` (vira aviso `1062`) ou `ON DUPLICATE KEY UPDATE col = col` | Upsert só com `$setOnInsert` |
| O mesmo, 20 requisições | Nenhum erro, 1 linha inserida | Igual, nas duas formas | 200 upserts em 10 chaves: 10 documentos, nenhum erro `11000` |
| Sem índice único na chave | O comando é recusado (`42P10`) | Não há conflito: o comando só insere, e a linha duplica | Documento duplicado, sem erro |
| Linha já existente no "não faça nada" | `RETURNING` não devolve nada; para lê-la, `SELECT` em seguida | 0 linhas afetadas | `upsertedCount = 0`, `modifiedCount = 0` |
| Em `REPEATABLE READ` | `40001` se a linha em conflito é mais nova que o snapshot | — | — |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| Ler, depois gravar | As duas corridas do contador feito à mão: chave duplicada na criação, lost update na atualização | [`01_read_then_write.sql`](./postgresql/01_read_then_write.sql) | [`01_read_then_write.sql`](./mysql/01_read_then_write.sql) | [`01_read_then_write.js`](./mongodb/01_read_then_write.js) |
| Upsert do contador | Um comando, nenhum erro, o contador fecha | [`02_on_conflict_do_update.sql`](./postgresql/02_on_conflict_do_update.sql) | [`02_on_duplicate_key_update.sql`](./mysql/02_on_duplicate_key_update.sql) | [`02_upsert_inc.js`](./mongodb/02_upsert_inc.js) |
| Duplicidade | `UNIQUE` + "não faça nada": uma linha, nenhum erro | [`03_on_conflict_do_nothing.sql`](./postgresql/03_on_conflict_do_nothing.sql) | [`03_insert_ignore.sql`](./mysql/03_insert_ignore.sql) | [`03_upsert_needs_unique_index.js`](./mongodb/03_upsert_needs_unique_index.js) |
| A armadilha de cada banco | Upsert em `REPEATABLE READ` (PostgreSQL); `REPLACE` (MySQL); upsert sem índice único (MongoDB) | [`04_snapshot_isolation.sql`](./postgresql/04_snapshot_isolation.sql) | [`04_replace_trap.sql`](./mysql/04_replace_trap.sql) | (em `03`) |

```bash
tools/run src/race_conditions/atomic_upsert/postgresql/02_on_conflict_do_update.sql
tools/verify src/race_conditions/atomic_upsert      # todos, com conferência
```

Trecho da saída real de `postgresql/02_on_conflict_do_update.sql`, com 50 conexões fazendo o mesmo upsert numa página nova:

```text
[paralelo x50] INSERT INTO page_views (page_url, view_count) VALUES ('/pricing', 1)
    50 sem erro, 0 com erro, em 0.34s
    linhas afetadas, somando as conexões: 50
    ✔ 50 conexões sem erro, como esperado
    ✔ 50 linha(s) afetada(s) no total, como esperado
[check] SELECT view_count FROM page_views WHERE page_url = '/pricing'
    view_count
    ----------
    50
    (1 linha)
    ✔ valor 50, como esperado
```

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30. Os 11 exemplos da pasta passam em `tools/verify src/race_conditions/atomic_upsert`.
