# Advisory locks: coordenação que não é sobre uma linha — Race conditions

## Intenção

*Garantir que um trabalho rode uma vez só, ou um processo de cada vez, quando não existe uma linha para travar: o lock é sobre uma chave que a aplicação inventa.*

---

## Regra de conduta

### O que fazer

- **Use advisory lock com chave lógica para a coordenação que não é sobre uma linha:** gerar o relatório do dia uma vez, processo singleton. Ele trava o "conceito", não uma linha que ainda não existe.
- **No PostgreSQL, prefira a versão transacional (`_xact_`) sempre que a seção crítica couber numa transação.** Advisory lock de sessão (`pg_advisory_lock`) exige liberar na mão em todo caminho, inclusive erro.
- **No MySQL, onde só existe o lock de sessão (`GET_LOCK`), solte com `RELEASE_LOCK` em todo caminho, inclusive o de erro, e confira o valor devolvido.** `0` (timeout) e `NULL` (erro) significam que o lock não é seu, e nenhum dos dois interrompe o código ([`mysql/01_get_lock.sql`](./mysql/01_get_lock.sql), [`mysql/03_session_lock_trap.sql`](./mysql/03_session_lock_trap.sql)).
- **Depois de pegar o lock, confira se o trabalho já foi feito.** O lock serializa, a conferência evita repetir: com 20 processos, 1 gerou o relatório e 19 viram "já feito" ([`postgresql/01_xact_lock.sql`](./postgresql/01_xact_lock.sql)).
- **Com mais de uma chave, trave sempre em ordem consistente:** evita deadlock ([`postgresql/04_lock_ordering.sql`](./postgresql/04_lock_ordering.sql), [`mysql/04_lock_ordering.sql`](./mysql/04_lock_ordering.sql)).

### Como fazer

- **PostgreSQL.** `BEGIN`, `SELECT pg_advisory_xact_lock(hashtext('chave'))`, o trabalho, `COMMIT`: o lock é liberado no fim da transação (código em [Em código](#em-código)). Para o processo singleton, `pg_try_advisory_xact_lock` não espera: devolve `false`, e quem não pegou sai ([`postgresql/02_try_lock_singleton.sql`](./postgresql/02_try_lock_singleton.sql)).
- **MySQL.** `GET_LOCK`, a transação inteira, `RELEASE_LOCK`, nessa ordem; `GET_LOCK(nome, 0)` não espera ([`mysql/02_try_lock_singleton.sql`](./mysql/02_try_lock_singleton.sql)). Trecho de [`mysql/01_get_lock.sql`](./mysql/01_get_lock.sql), sessão A:

  ```sql
  SELECT GET_LOCK('report:2027-01-10', 10);
  START TRANSACTION;
  SELECT count(*) FROM daily_reports WHERE day = '2027-01-10';
  INSERT INTO daily_reports (day, generated_by) VALUES ('2027-01-10', 'A');
  COMMIT;
  SELECT RELEASE_LOCK('report:2027-01-10');
  ```

- **MongoDB.** Documento de lock com lease, adquirido com `findOneAndUpdate` e upsert. Capture o erro `11000`, que é o "lock ocupado", e solte com `deleteOne({ _id, owner })`, para só o dono apagar. Trecho de [`mongodb/01_lease_lock.js`](./mongodb/01_lease_lock.js):

  ```js
  const acquire = async (name, owner, leaseMs) => {
    try {
      await db.locks.findOneAndUpdate(
        { _id: name, expiresAt: { $lt: new Date() } },
        { $set: { owner, expiresAt: new Date(Date.now() + leaseMs) } },
        { upsert: true, returnDocument: "after" });
      return true;
    } catch (error) {
      if (error.code === 11000) return false; // chave duplicada no _id = lock ocupado
      throw error;
    }
  };
  ```

- **Lease no MongoDB.** Renove o lease enquanto trabalha (`updateOne({ _id, owner }, { $set: { expiresAt } })`; 0 documentos modificados = perdeu o lock) e proteja o resultado com índice único: mesmo com o lock furado, o segundo relatório do dia recebeu `11000` ([`mongodb/03_lease_expiry.js`](./mongodb/03_lease_expiry.js)).
- **Lock preso.** No PostgreSQL o lock de sessão é contado, um unlock para cada lock; as saídas de emergência são `pg_advisory_unlock_all()`, `DISCARD ALL` e o fim da conexão ([`postgresql/03_session_lock_trap.sql`](./postgresql/03_session_lock_trap.sql)). No MySQL é `RELEASE_ALL_LOCKS()`; depois de um deadlock entre chaves (erro `3058`, não `1213`) nada é desfeito, então solte os locks que a sessão já tinha ([`mysql/04_lock_ordering.sql`](./mysql/04_lock_ordering.sql)).

### Quando fazer

- **Use** quando a coordenação não é sobre uma linha, e em "verificar ausência e criar" quando não há constraint natural. Quando a regra é unicidade, a ferramenta é a constraint única ([`check_for_absence`](../check_for_absence)).
- **Serialize de propósito** quando a ferramenta elegante não cobre o padrão de acesso: correção primeiro, throughput depois.
- **Versão de sessão:** só quando a seção crítica não couber numa transação, ou no MySQL, que não tem outra.
- **Versão "try":** quando quem perde deve desistir em vez de esperar. Com 20 disparos simultâneos, 1 rodou e 19 saíram ([`postgresql/02_try_lock_singleton.sql`](./postgresql/02_try_lock_singleton.sql), [`mysql/02_try_lock_singleton.sql`](./mysql/02_try_lock_singleton.sql)).
- **Não conte com o lease do MongoDB como exclusão garantida** quando o trabalho pode passar do prazo: outro processo assumiu o lock com o primeiro ainda trabalhando, e os dois geraram o relatório ([`mongodb/03_lease_expiry.js`](./mongodb/03_lease_expiry.js)).

### Quando pedir autorização ao desenvolvedor

- Antes de serializar um fluxo inteiro com mutex (o checkout inteiro, ou por produto): é aceitar perder paralelismo, um trade-off que tem de ser explícito.
- Antes de escolher o prazo do lease no MongoDB e o que fazer se o trabalho passar dele.
- Antes de forçar a liberação de um lock preso num banco em uso (`pg_advisory_unlock_all()`, `DISCARD ALL`, `RELEASE_ALL_LOCKS()` ou derrubar a conexão que o segura).
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## Sobre advisory locks

### Quando as correções óbvias falham

Um checkout vendia item limitado além do estoque; a equipe tentou, em sequência, transação, `SELECT FOR UPDATE` "liberalmente" e otimização de paralelismo, e continuou vendendo a mais, com deadlocks de brinde.

| Passo | O que foi feito | Resultado |
| --- | --- | --- |
| Tentativa 1 | Transação | Continuou vendendo a mais |
| Tentativa 2 | `FOR UPDATE` "liberal" | Continuou vendendo a mais |
| Tentativa 3 | Otimizar paralelismo | Vendas a mais e deadlocks |
| Solução final | Mutex distribuído | Correto, sem paralelismo |

O padrão problemático era "verificar ausência antes de criar" (check-for-absence): consultar se já existe algo e, não existindo, inserir. Isso é diferente de decrementar estoque: **não há linha para travar**. O que você quer proteger é a inexistência de um registro. Transação sozinha não resolve, e `FOR UPDATE` também não, se não houver uma linha comum que todos travem. Travar registros relacionados "ao redor" do problema dá falsa sensação de segurança. O padrão inteiro está em [`check_for_absence`](../check_for_absence).

**A solução final.** Pragmática e um pouco decepcionante: mutex distribuído no checkout, aceitando perder paralelismo. A lição de senioridade é o trade-off explícito: correção primeiro, throughput depois, e reconhecer quando a ferramenta elegante não cobre o padrão.

"Usar transação + `FOR UPDATE`" é o começo, não o fim: o padrão de acesso (decrementar linha existente × criar se não existir × travar várias coisas) é que determina a ferramenta, e às vezes a resposta certa é serializar de propósito e aceitar o custo.

### As saídas para "verificar ausência e criar"

São três: constraint `UNIQUE`, advisory lock e `SERIALIZABLE`. A do advisory lock é a que serve quando não há constraint natural; as outras duas estão em [`check_for_absence`](../check_for_absence).

```sql
-- (b) Quando não há constraint natural: advisory lock por chave lógica
--     (trava o "conceito", não uma linha que ainda não existe)
BEGIN;
SELECT pg_advisory_xact_lock(hashtext('checkout:produto:42'));
-- verificar ausência + criar, agora serializado por produto
COMMIT;  -- lock liberado no fim da transação
```

No MongoDB:

```js
// Sem unicidade natural: documento de lock com lease (o "mutex"),
// adquirido atomicamente e com expiração para não travar para sempre.
const lock = await db.locks.findOneAndUpdate(
  { _id: "checkout:produto:42", expiresAt: { $lt: new Date() } },
  { $set: { owner: workerId, expiresAt: new Date(Date.now() + 30_000) } },
  { upsert: true, returnDocument: "after" }
);
```

Se o lock não existe, o upsert insere; se existe e venceu, o filtro casa e troca o dono. Se existe e ainda vale, o filtro não casa, o upsert tenta inserir o mesmo `_id` e a chamada lança o erro `11000`: esse erro é o "lock ocupado", e a aplicação tem de capturá-lo ([`mongodb/01_lease_lock.js`](./mongodb/01_lease_lock.js)).

A expiração evita o lock preso para sempre e cria o risco inverso: quando o trabalho passa do lease, outro processo assume o lock com o primeiro ainda trabalhando, e os dois fazem o trabalho ([`mongodb/03_lease_expiry.js`](./mongodb/03_lease_expiry.js)).

### Casar a ferramenta com o padrão de contenção

Não existe "a" solução; existe a ferramenta certa para cada forma de disputa.

| Quando | Use |
| --- | --- |
| Coordenação que não é sobre uma linha (gerar o relatório do dia uma vez, processo singleton) | Advisory lock com chave lógica. A versão `pg_advisory_xact_lock` libera sozinha no commit, e travar sempre em ordem consistente evita deadlock |

> Complemento, medido em [`postgresql/01_xact_lock.sql`](./postgresql/01_xact_lock.sql) e [`postgresql/02_try_lock_singleton.sql`](./postgresql/02_try_lock_singleton.sql): com 20 processos gerando o relatório do mesmo dia, 1 gerou e 19 viram "já feito". No processo singleton, com `pg_try_advisory_xact_lock`, que não espera, 1 rodou e 19 saíram.

> Complemento, medido em [`postgresql/04_lock_ordering.sql`](./postgresql/04_lock_ordering.sql) e [`mysql/04_lock_ordering.sql`](./mysql/04_lock_ordering.sql): duas chaves travadas em ordens opostas deram deadlock (`40P01` no PostgreSQL 16, `3058` no MySQL 8.4). Travadas sempre na mesma ordem, viraram fila.

### Em código

```sql
-- 3) Advisory lock transacional: mutex por chave lógica
BEGIN;
SELECT pg_advisory_xact_lock(hashtext('relatorio:2027-01-10'));
-- ... trabalho que só um processo pode fazer ...
COMMIT;
```

No MongoDB, o equivalente do advisory lock é o documento de lock com lease/expiração, o do bloco da seção anterior.

**Armadilha.** Advisory lock de sessão (`pg_advisory_lock`) exige liberar na mão em todo caminho, inclusive erro. No PostgreSQL, prefira a versão transacional (`_xact_`) sempre que a seção crítica couber numa transação. No MySQL só existe o lock de sessão, `GET_LOCK`: `COMMIT` e `ROLLBACK` não soltam, só `RELEASE_LOCK` ou o fim da conexão ([`mysql/01_get_lock.sql`](./mysql/01_get_lock.sql), [`mysql/03_session_lock_trap.sql`](./mysql/03_session_lock_trap.sql)).

> Complemento, medido em [`postgresql/03_session_lock_trap.sql`](./postgresql/03_session_lock_trap.sql): o lock de sessão sobreviveu ao erro, ao `ROLLBACK` e a um `COMMIT`, e a conexão, já `idle`, continuou dona dele. O de transação sumiu no momento do erro, antes do `ROLLBACK` ([`postgresql/01_xact_lock.sql`](./postgresql/01_xact_lock.sql)).

### O mapa que fica

| Padrão do problema | SQL | MongoDB |
| --- | --- | --- |
| Coordenação sem linha (singleton, relatório) | `pg_advisory_xact_lock(chave)` no PostgreSQL, `GET_LOCK(nome, timeout)` no MySQL ([`mysql/01_get_lock.sql`](./mysql/01_get_lock.sql)) | documento de lock com lease |

Race condition nasce quando uma decisão depende de um valor que pode mudar entre a leitura e a escrita. Todas as soluções fazem uma de três coisas:

- Serializar quem decide: lock ou mutex.
- Fundir verificação e escrita numa operação atômica: update condicional, upsert, constraint.
- Detectar o conflito e repetir: versão otimista, `SERIALIZABLE`, deadlock com retry.

Transação e nível de isolamento, sozinhos, não fazem nenhuma das três pela sua decisão. Advisory lock e mutex distribuído são da primeira família, junto do `SELECT ... FOR UPDATE`: um de cada vez.

### Frase de entrevista

"Se o padrão é verificar ausência antes de criar, lock de linha não protege nada; eu uso constraint única quando a regra é unicidade, e advisory lock ou serialização explícita quando não é."

"Eu escolho pela forma da contenção: update condicional para decremento, `FOR UPDATE` para ler-decidir-escrever, `SKIP LOCKED` para fila, advisory lock para coordenação sem linha, `SERIALIZABLE` com retry quando a regra é complexa, e constraint única quando a regra é unicidade."

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos usam `daily_reports (id, day, generated_by)` e o trabalho "gerar o relatório do dia uma vez só", com sessões concorrentes de verdade: conferem quem pega o lock, quem espera, o que solta o lock e o que acontece depois de um erro.

| | PostgreSQL 16 | MySQL 8.4 | MongoDB 8 |
| --- | --- | --- | --- |
| Lock por chave lógica | `pg_advisory_xact_lock(chave)` (transação) e `pg_advisory_lock(chave)` (sessão) | `GET_LOCK(nome, timeout)`, só de sessão | Documento de lock com lease |
| Chave | `bigint`, ou dois `int` | Texto de até 64 caracteres (erro `4163` acima disso) | O `_id` do documento |
| Quem chega depois | Espera sem prazo | Espera até o timeout em segundos e recebe `0`; não é erro | Recebe o erro `11000`; se quiser esperar, tenta de novo |
| Não esperar | `pg_try_advisory_xact_lock`: `false` | `GET_LOCK(nome, 0)`: `0` | Já é assim |
| `COMMIT` / `ROLLBACK` | Soltam o de transação; não soltam o de sessão | Não soltam | Não soltam |
| Erro no meio | O de transação some no momento do erro; o de sessão fica | Fica | Fica |
| Reentrante | Sim, contado: um unlock por lock | Sim, contado: um `RELEASE_LOCK` por `GET_LOCK` | Não: a segunda tentativa do mesmo dono também recebe `11000` |
| Soltar o lock de outro | `pg_advisory_unlock` devolve `false` e um `WARNING` | `RELEASE_LOCK` devolve `0`; `NULL` se o lock não existe | `deleteOne` com o dono no filtro apaga 0 documentos |
| Soltar tudo | `pg_advisory_unlock_all()`, `DISCARD ALL` | `RELEASE_ALL_LOCKS()` (devolve quantos) | — |
| A conexão cai | O lock some; quem esperava acorda | Igual | O documento fica; só o lease libera |
| Deadlock entre chaves | `40P01`, depois de `deadlock_timeout`; a vítima perde a transação | Erro `3058` na hora, para quem fechou o ciclo; os locks que ela já tinha continuam com ela | Não há espera, então não há ciclo |
| Ver os locks | `pg_locks`, `locktype = 'advisory'` | `performance_schema.metadata_locks`, `object_type = 'USER LEVEL LOCK'` | A própria coleção de locks |
| Relógio do lease | — | — | O de quem pede o lock. O filtro com `$$NOW` não é aceito num upsert (`$expr is not allowed in the query predicate for an upsert`); a alternativa testada casa só pelo `_id` e decide num pipeline, com `$cond` |
| Gerar o relatório sem lock, 20 processos | Os 20 geraram (o exemplo confere "mais de 1") | Igual | Igual |
| Gerar o relatório com lock, 20 processos | 1 gerou, 19 viram "já feito" | Igual | Igual |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| Gerar uma vez | O lock por chave lógica serializa; quem chega depois confere e não repete | [`01_xact_lock.sql`](./postgresql/01_xact_lock.sql) | [`01_get_lock.sql`](./mysql/01_get_lock.sql) | [`01_lease_lock.js`](./mongodb/01_lease_lock.js) |
| Processo singleton | Quem não consegue o lock desiste sem esperar | [`02_try_lock_singleton.sql`](./postgresql/02_try_lock_singleton.sql) | [`02_try_lock_singleton.sql`](./mysql/02_try_lock_singleton.sql) | (em `01`) |
| A armadilha | O lock que sobrevive ao erro e ao pool (SQL); o lease que vence no meio do trabalho (MongoDB) | [`03_session_lock_trap.sql`](./postgresql/03_session_lock_trap.sql) | [`03_session_lock_trap.sql`](./mysql/03_session_lock_trap.sql) | [`03_lease_expiry.js`](./mongodb/03_lease_expiry.js) |
| Mais de uma chave | Ordens opostas dão deadlock; ordem fixa dá fila | [`04_lock_ordering.sql`](./postgresql/04_lock_ordering.sql) | [`04_lock_ordering.sql`](./mysql/04_lock_ordering.sql) | — |

```bash
tools/run src/race_conditions/advisory_locks/postgresql/03_session_lock_trap.sql
tools/verify src/race_conditions/advisory_locks      # todos, com conferência
```

Trecho da saída real de `postgresql/03_session_lock_trap.sql`, depois de a conexão A pegar o lock de sessão, receber um erro dentro da transação e mandar `ROLLBACK`:

```text
[check] SELECT a.state FROM pg_locks AS l JOIN pg_stat_activity AS a USING (pid) WHERE l.locktype = 'advisory' AND l.granted
    state
    -----
    idle
    (1 linha)
    ✔ valor idle, como esperado
[B] SELECT pg_try_advisory_lock(hashtext('report:2027-01-10'))
    pg_try_advisory_lock
    --------------------
    False
    (1 linha)
    ✔ valor False, como esperado
[B] SELECT pg_advisory_lock(hashtext('report:2027-01-10'))
    ✔ bloqueada, esperando lock
```

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 e MongoDB 8.3.18, em 2026-12-30. Os 10 exemplos da pasta passam em `tools/verify src/race_conditions/advisory_locks`.
