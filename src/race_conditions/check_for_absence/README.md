# Verificar ausência antes de criar — Race conditions

## Intenção

*Impedir que duas requisições que perguntam "já existe?" recebam "não" ao mesmo tempo e criem as duas: quando o que se protege é a inexistência de um registro, não há linha para travar.*

---

## Regra de conduta

### O que fazer

- Quando o padrão é "verificar ausência antes de criar", não conte com transação nem com lock de linha sobre o que não existe: não há linha para travar. O que você quer proteger é a inexistência de um registro.
- Use constraint única quando a regra é unicidade: o banco é o árbitro, sem lock manual. É a solução mais forte também no MongoDB, com índice único.
- Quando não há constraint natural, use advisory lock por chave lógica ou serialização explícita. Se existe uma linha comum que todos travem (a sala, o produto), trave-a antes de verificar ([`postgresql/03_common_row_and_snapshot.sql`](./postgresql/03_common_row_and_snapshot.sql)).
- Pegue o lock antes da primeira leitura da transação: em `REPEATABLE READ` a primeira consulta fixa o snapshot, e a verificação feita depois do lock continua vendo o banco de antes ([`mysql/03_common_row_and_snapshot.sql`](./mysql/03_common_row_and_snapshot.sql)).
- Ponha a correção primeiro e o throughput depois, com o trade-off explícito, e reconheça quando a ferramenta elegante não cobre o padrão.

### Como fazer

O código de cada saída, em SQL e em MongoDB, está em [As saídas para "verificar ausência e criar"](#as-saídas-para-verificar-ausência-e-criar).

- **Unicidade.** Crie a constraint `UNIQUE` (índice único no MongoDB), insira sem verificar antes e trate a chave duplicada como 409: `23505` no PostgreSQL, `1062` no MySQL, `11000` no MongoDB. No PostgreSQL o erro aborta a transação em curso; no MySQL desfaz só o `INSERT` ([`postgresql/04_unique_constraint.sql`](./postgresql/04_unique_constraint.sql), [`mysql/04_unique_constraint.sql`](./mysql/04_unique_constraint.sql), [`mongodb/04_unique_index.js`](./mongodb/04_unique_index.js)).
- **Lock por chave lógica.** No PostgreSQL, `pg_advisory_xact_lock(hashtext('...'))` como primeiro comando da transação; ele é solto no fim dela ([`postgresql/05_advisory_lock.sql`](./postgresql/05_advisory_lock.sql)). No MySQL, `GET_LOCK` antes de abrir a transação e `RELEASE_LOCK` depois do `COMMIT`: o lock é da sessão, e o `COMMIT` não o solta ([`mysql/05_named_lock.sql`](./mysql/05_named_lock.sql)).
- **Documento de lock com lease, no MongoDB.** Adquira com `findOneAndUpdate` e upsert, capture o erro `11000`, que quer dizer "lock ocupado", e solte com `deleteOne` com o dono no filtro. Dê ao lease um prazo maior que o trabalho: quando o trabalho passou do prazo, outro dono adquiriu o lock ([`mongodb/05_lock_document_lease.js`](./mongodb/05_lock_document_lease.js)).
- **`SERIALIZABLE`.** Repita a transação inteira; retry não é opcional nesse desenho. O erro a repetir é `40001` no PostgreSQL e deadlock `1213` no MySQL ([`postgresql/06_serializable_retry.sql`](./postgresql/06_serializable_retry.sql), [`mysql/06_serializable_is_locking.sql`](./mysql/06_serializable_is_locking.sql)).
- **Retry como parte do desenho.** Com locks múltiplos, trate retry-on-deadlock como parte do desenho, não como exceção. No InnoDB, o `FOR UPDATE` sobre a ausência seguido de `INSERT` deu deadlock para 19 de 20 requisições ([`mysql/02_gap_lock_deadlock.sql`](./mysql/02_gap_lock_deadlock.sql)).

### Quando fazer

- **Constraint única:** quando a regra é unicidade.
- **Advisory lock, linha comum ou mutex:** quando não há constraint natural, como na regra "até 3 por sala e dia" ([`postgresql/05_advisory_lock.sql`](./postgresql/05_advisory_lock.sql)).
- **`SERIALIZABLE` com retry:** quando a regra é complexa demais para lock manual.
- **Não use, para esta corrida:** transação sem lock ([`postgresql/01_absence_race.sql`](./postgresql/01_absence_race.sql)); `FOR UPDATE` na própria verificação de ausência ([`postgresql/02_nothing_to_lock.sql`](./postgresql/02_nothing_to_lock.sql)); lock em registros relacionados "ao redor" do problema, que nem todos travam.
- **No MongoDB, não use transação no lugar do índice único:** ela detecta duas escritas no mesmo documento, não duas inserções ([`mongodb/02_transaction_does_not_detect.js`](./mongodb/02_transaction_does_not_detect.js)).

### Quando pedir autorização ao desenvolvedor

- Antes de criar constraint `UNIQUE` ou índice único numa tabela ou coleção que já tem dados.
- Antes de serializar um fluxo de propósito (mutex, advisory lock, linha comum), aceitando perder paralelismo: quanto throughput se pode ceder é decisão do negócio.
- Antes de usar `SERIALIZABLE` ou trocar o nível de isolamento da transação ou do banco: quando o nível não está descrito, pergunte (regra de [`isolation`](../isolation)).
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## Quando as correções óbvias falham

O ponto de partida não é um tutorial, é um post-mortem curto e honesto de um caso real. Um checkout vendia item limitado além do estoque; a equipe tentou, em sequência, transação, `SELECT FOR UPDATE` "liberalmente" e otimização de paralelismo, e continuou vendendo a mais, com deadlocks de brinde. É o caso que mostra onde as correções clássicas ([`last_item_problem`](../last_item_problem), [`select_for_update`](../select_for_update)) param de funcionar.

**A ideia que fica:** verificar ausência antes de criar: não há linha para travar.

```mermaid
flowchart LR
    A["tentativa 1<br/>Transação<br/>continuou vendendo a mais"] --> B["tentativa 2<br/>FOR UPDATE “liberal”<br/>continuou vendendo a mais"]
    B --> C["tentativa 3<br/>Otimizar paralelismo<br/>vendas a mais e deadlocks"]
    C --> D["solução final<br/>Mutex distribuído<br/>correto, sem paralelismo"]
```

### O padrão: verificar ausência antes de criar

O padrão problemático era "verificar ausência antes de criar" (*check-for-absence*): consultar se já existe algo e, não existindo, inserir. Isso é diferente de decrementar estoque: não há linha para travar. O que você quer proteger é a inexistência de um registro.

> Complemento, medido em [`postgresql/01_absence_race.sql`](./postgresql/01_absence_race.sql), [`mysql/01_absence_race.sql`](./mysql/01_absence_race.sql) e [`mongodb/01_absence_race.js`](./mongodb/01_absence_race.js): com 20 requisições simultâneas que verificam e inserem, de 17 a 20 reservas entraram para a mesma sala e o mesmo dia.

**Transação sozinha não resolve.** E `FOR UPDATE` também não, se não houver uma linha comum que todos travem. No PostgreSQL, o `SELECT ... FOR UPDATE` da verificação devolve zero linhas e trava zero linhas: 20 de 20 reservaram ([`postgresql/02_nothing_to_lock.sql`](./postgresql/02_nothing_to_lock.sql)). No InnoDB, em `REPEATABLE READ`, ele trava o intervalo do índice onde a linha estaria, e a corrida vira deadlock: 1 reserva entrou e as outras 19 receberam o erro `1213`; em `READ COMMITTED`, as duas inserem ([`mysql/02_gap_lock_deadlock.sql`](./mysql/02_gap_lock_deadlock.sql)). Travar registros relacionados "ao redor" do problema dá falsa sensação de segurança.

> Complemento, medido em [`postgresql/03_common_row_and_snapshot.sql`](./postgresql/03_common_row_and_snapshot.sql) e [`mysql/03_common_row_and_snapshot.sql`](./mysql/03_common_row_and_snapshot.sql): quando existe uma linha comum (a da sala) e todos a travam com `FOR UPDATE` antes de verificar, 1 reservou e 19 leram "já reservado", sem erro.

**Deadlock virou rotina.** Ao envolver tudo em transação com locks múltiplos, precisaram de retry-on-deadlock como parte do desenho, não como exceção.

**A armadilha sutil: o snapshot.** Para maximizar paralelismo, a equipe travava um registro, validava, travava outro… Mas a primeira consulta ("verificar ausência") fixava o snapshot da transação (leitura consistente): tudo que a transação enxergava era o banco como estava naquele instante. Enquanto trabalhavam "protegidos", processos paralelos faziam exatamente a mesma verificação sobre o mesmo snapshot vazio, e todos criavam.

O snapshot é fixado assim em `REPEATABLE READ`, que é o nível padrão do MySQL ([`mysql/03_common_row_and_snapshot.sql`](./mysql/03_common_row_and_snapshot.sql)). No nível padrão do PostgreSQL (`READ COMMITTED`), cada comando enxerga o que foi confirmado até ele começar, e a armadilha só aparece se a transação pedir `REPEATABLE READ` ([`postgresql/03_common_row_and_snapshot.sql`](./postgresql/03_common_row_and_snapshot.sql)). No MySQL, a mesma verificação feita como leitura com lock (`... FOR SHARE`) não usa o snapshot: devolveu 1 no mesmo ponto.

**A solução final.** Pragmática e um pouco decepcionante: mutex distribuído no checkout, aceitando perder paralelismo. A lição de senioridade é o trade-off explícito: correção primeiro, throughput depois, e reconhecer quando a ferramenta elegante não cobre o padrão.

### As saídas para "verificar ausência e criar"

SQL, na forma do PostgreSQL:

```sql
-- (a) A melhor quando a regra é unicidade: constraint UNIQUE faz o banco
--     ser o árbitro, sem lock manual. O segundo INSERT recebe 23505 → 409.
ALTER TABLE bookings ADD CONSTRAINT one_per_room_day UNIQUE (room_id, day);
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'eu');

-- (b) Quando não há constraint natural: advisory lock por chave lógica
--     (trava o "conceito", não uma linha que ainda não existe)
BEGIN;
SELECT pg_advisory_xact_lock(hashtext('checkout:produto:42'));
-- verificar ausência + criar, agora serializado por produto
COMMIT;  -- lock liberado no fim da transação

-- (c) SERIALIZABLE: o banco detecta o conflito e aborta um dos lados (40001);
--     a aplicação repete a transação inteira.
BEGIN ISOLATION LEVEL SERIALIZABLE;
-- verificar ausência + criar
COMMIT;
```

No MySQL, as mesmas três saídas se comportam assim:

- **(a)** O segundo `INSERT` recebe o erro `1062`, que desfaz só o `INSERT`; no PostgreSQL o `23505` aborta a transação em curso ([`mysql/04_unique_constraint.sql`](./mysql/04_unique_constraint.sql), [`postgresql/04_unique_constraint.sql`](./postgresql/04_unique_constraint.sql)).
- **(b)** O lock por chave lógica é o `GET_LOCK`, que é da sessão: o `COMMIT` não solta, só o `RELEASE_LOCK` ([`mysql/05_named_lock.sql`](./mysql/05_named_lock.sql)).
- **(c)** O `SERIALIZABLE` trava em vez de detectar: a verificação vira `FOR SHARE`, 1 reserva entra e 16 a 19 das outras recebem deadlock `1213`. No PostgreSQL ninguém espera, 1 confirma e 19 recebem `40001` ([`mysql/06_serializable_is_locking.sql`](./mysql/06_serializable_is_locking.sql), [`postgresql/06_serializable_retry.sql`](./postgresql/06_serializable_retry.sql)).

MongoDB:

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

// Sem unicidade natural: documento de lock com lease (o "mutex" do caso de checkout),
// adquirido atomicamente e com expiração para não travar para sempre.
const lock = await db.locks.findOneAndUpdate(
  { _id: "checkout:produto:42", expiresAt: { $lt: new Date() } },
  { $set: { owner: workerId, expiresAt: new Date(Date.now() + 30_000) } },
  { upsert: true, returnDocument: "after" }
);
```

> Complemento, medido em [`mongodb/05_lock_document_lease.js`](./mongodb/05_lock_document_lease.js): quando o lock existe e ainda é válido, o filtro não casa, o upsert tenta inserir o mesmo `_id` e o `findOneAndUpdate` lança o erro `11000`, em vez de devolver `null`. Lock ocupado se trata capturando o `11000`.

**Por que este caso importa.** É o contraponto sênior aos tutoriais. Mostra que "usar transação + `FOR UPDATE`" é o começo, não o fim: o padrão de acesso (decrementar linha existente × criar se não existir × travar várias coisas) é que determina a ferramenta, e às vezes a resposta certa é serializar de propósito e aceitar o custo.

**Frase de entrevista:**

> "Se o padrão é verificar ausência antes de criar, lock de linha não protege nada; eu uso constraint única quando a regra é unicidade, e advisory lock ou serialização explícita quando não é."

## Casar a ferramenta com o padrão de contenção

Não existe "a" solução; existe a ferramenta certa para cada forma de disputa. O que cabe a este tema:

| Quando | Use |
| --- | --- |
| Regra complexa demais para lock manual | `SERIALIZABLE`: no PostgreSQL o banco detecta a anomalia e aborta com SQLSTATE `40001`; no MySQL o nível trava, e o erro é o deadlock `1213`. O preço é a aplicação repetir a transação inteira; retry não é opcional nesse desenho |
| Duplicidade | Constraint `UNIQUE` + `ON CONFLICT DO NOTHING`, deixando o banco arbitrar |

```sql
-- 4) SERIALIZABLE + retry na aplicação ao receber 40001
BEGIN ISOLATION LEVEL SERIALIZABLE;
-- ler, decidir, escrever
COMMIT;
```

```js
// 4) SERIALIZABLE → transação multi-documento; conflito = erro transitório,
//    session.withTransaction já faz retry automático dos transitórios
await session.withTransaction(async () => { /* ler, decidir, escrever */ });
```

No MongoDB, a transação só detecta a corrida de ausência quando as transações escrevem num documento comum (o da sala): 1 reserva entra e as outras repetem por `WriteConflict`. Sem documento comum, cada transação insere um documento novo, não há `WriteConflict`, e as duas confirmam ([`mongodb/02_transaction_does_not_detect.js`](./mongodb/02_transaction_does_not_detect.js)).

O nível `SERIALIZABLE` está em [`serializable`](../serializable), o `ON CONFLICT` em [`atomic_upsert`](../atomic_upsert) e o advisory lock em [`advisory_locks`](../advisory_locks).

### O mapa que fica

Dos oito formatos de problema do [mapa do assunto](../README.md), os deste tema, com a ferramenta de cada um em SQL e em MongoDB:

| Padrão do problema | SQL | MongoDB |
| --- | --- | --- |
| Criar se não existir / unicidade | constraint `UNIQUE` (+ tratar `23505` no PostgreSQL, `1062` no MySQL) | índice único (+ tratar `11000`) |
| Coordenação sem linha (singleton, relatório) | `pg_advisory_xact_lock(chave)` no PostgreSQL, `GET_LOCK` no MySQL | documento de lock com lease (ocupado = erro `11000`) |
| Regra complexa, conflito detectável depois | `SERIALIZABLE` + retry em `40001` no PostgreSQL e em `1213` no MySQL | transação + retry de erro transitório, se as transações escrevem num documento comum |

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos usam `bookings (id, room_id, day, guest)` e, no exemplo 03, `rooms (id, name)`. As contagens foram medidas com 20 requisições simultâneas para a mesma sala e o mesmo dia.

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 |
| --- | --- | --- | --- |
| Verificar e inserir, sem proteção | 17 a 20 reservas | 19 a 20 reservas | 20 reservas |
| O mesmo dentro de uma transação | Igual | Igual | Igual: cada transação insere um documento novo, não há `WriteConflict` |
| `FOR UPDATE` na verificação | Zero linhas, nada travado: 20 reservas | Gap lock: 1 reserva e 19 deadlocks (`1213`). Em `READ COMMITTED`, as duas inserem | — |
| O que o `FOR UPDATE` sobre a ausência trava | Nada | O intervalo do índice entre as chaves vizinhas: uma reserva de outra sala ficou esperando | — |
| Travar uma linha comum antes de verificar | 1 reserva, 19 "já reservado" | Igual | Escrever no documento da sala dentro da transação: 1 reserva, as outras repetem por `WriteConflict` |
| Armadilha do snapshot | Não no nível padrão; sim em `REPEATABLE READ` | Sim no nível padrão | — |
| Chave duplicada | SQLSTATE `23505` | Erro `1062` (SQLSTATE `23000`) | Erro `11000` |
| `INSERT` de chave que outra transação ainda não confirmou | Espera; depois `23505`, ou entra se a outra desfez | Igual, com `1062` | — |
| Chave duplicada no meio da transação | Aborta a transação (`25P02` até o `ROLLBACK`) | Desfaz só o `INSERT`; o resto da transação continua valendo | — |
| Lock por chave lógica | `pg_advisory_xact_lock`, solto no fim da transação | `GET_LOCK`, da sessão: `COMMIT` não solta, só `RELEASE_LOCK` | Documento de lock com lease; ocupado = erro `11000` |
| Regra "até 3 por sala e dia" com esse lock | 3 reservas, 17 "lotado" | Igual | Igual |
| `SERIALIZABLE` | Ninguém espera; 1 confirma, 19 recebem `40001` | Trava: a verificação vira `FOR SHARE`; 1 reserva, e 16 a 19 das outras recebem deadlock `1213` | A transação não detectou a corrida (linha 2) |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| A corrida | Duas verificações, zero linhas, duas inserções | [`01_absence_race.sql`](./postgresql/01_absence_race.sql) | [`01_absence_race.sql`](./mysql/01_absence_race.sql) | [`01_absence_race.js`](./mongodb/01_absence_race.js) |
| Travar o que não existe | `FOR UPDATE` e transação sobre a ausência, em cada banco | [`02_nothing_to_lock.sql`](./postgresql/02_nothing_to_lock.sql) | [`02_gap_lock_deadlock.sql`](./mysql/02_gap_lock_deadlock.sql) | [`02_transaction_does_not_detect.js`](./mongodb/02_transaction_does_not_detect.js) |
| Linha comum e snapshot | Travar a linha-mãe funciona; ler antes do lock reabre a corrida | [`03_common_row_and_snapshot.sql`](./postgresql/03_common_row_and_snapshot.sql) | [`03_common_row_and_snapshot.sql`](./mysql/03_common_row_and_snapshot.sql) | (ver `02`) |
| Unicidade | O banco arbitra: um entra, os outros recebem chave duplicada | [`04_unique_constraint.sql`](./postgresql/04_unique_constraint.sql) | [`04_unique_constraint.sql`](./mysql/04_unique_constraint.sql) | [`04_unique_index.js`](./mongodb/04_unique_index.js) |
| Lock por chave lógica | Regra sem unicidade natural (3 por sala e dia) | [`05_advisory_lock.sql`](./postgresql/05_advisory_lock.sql) | [`05_named_lock.sql`](./mysql/05_named_lock.sql) | [`05_lock_document_lease.js`](./mongodb/05_lock_document_lease.js) |
| `SERIALIZABLE` | O banco aborta um lado; a aplicação repete | [`06_serializable_retry.sql`](./postgresql/06_serializable_retry.sql) | [`06_serializable_is_locking.sql`](./mysql/06_serializable_is_locking.sql) | — |

```bash
tools/run src/race_conditions/check_for_absence/mysql/03_common_row_and_snapshot.sql
tools/verify src/race_conditions/check_for_absence      # todos, com conferência
```

Trecho da saída real da armadilha do snapshot no MySQL (grades de resultado omitidas). B já tinha feito uma leitura antes de A reservar e confirmar:

```text
[B] SELECT id FROM rooms WHERE id = 1 FOR UPDATE
    ✔ 1 linha(s), como esperado
[B] SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10'
    ✔ valor 0, como esperado
[B] SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10' FOR SHARE
    ✔ valor 1, como esperado
[B] INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'bia')
    ✔ 1 linha(s), como esperado
[B] COMMIT
    ok
[check] SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10'
    ✔ valor 2, como esperado
```

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30. Os 16 exemplos da pasta passam em `tools/verify src/race_conditions/check_for_absence`.
