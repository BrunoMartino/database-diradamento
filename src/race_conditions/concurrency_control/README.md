# Controle de concorrência: lock pessimista e lock otimista — Race conditions

## Intenção

*Decidir quem fica com uma linha disputada por duas transações: travar a linha antes de decidir (pessimista) ou deixar todos avançarem e conferir na hora de gravar (otimista).*

---

## Regra de conduta

### O que fazer

- O padrão da nossa forma de controle de concorrência vai ser sempre o lock pessimista, a menos que o desenvolvedor fale de forma explícita que pode usar o otimista.
- Trave a linha de forma exclusiva pela tx antes de decidir quem fica com ela: a primeira termina (commit/rollback) antes das demais travadas decidirem.
- Não deixe ler, decidir e gravar sem controle, nem dentro de uma transação: com 20 clientes ao mesmo tempo, os 20 receberam "reservado" para o mesmo assento, nos três bancos ([`01_no_control`](./postgresql/01_no_control.sql)).
- Diante de congestão crônica de escrita, revise o schema/modelo/desenho do banco: não é a troca do lock que vai resolver.

### Como fazer

- **PostgreSQL e MySQL:** `BEGIN`, `SELECT ... FOR UPDATE` na linha, decisão com o valor travado, `UPDATE`, `COMMIT`. O SQL está em [Lock pessimista](#lock-pessimista). Quem chega depois espera e relê: de 20 clientes, 1 reservou e 19 leram "ocupado", sem erro e sem retry ([`postgresql/02_pessimistic_lock.sql`](./postgresql/02_pessimistic_lock.sql), [`mysql/02_pessimistic_lock.sql`](./mysql/02_pessimistic_lock.sql)).
- **MongoDB:** não existe `FOR UPDATE`. Abra uma transação e faça de uma escrita no documento a primeira operação; quem chega depois recebe `WriteConflict` (112) e repete. Use `session.withTransaction`, que repete sozinho, com uma função que possa rodar mais de uma vez ([`mongodb/02_pessimistic_lock.js`](./mongodb/02_pessimistic_lock.js)).
- **Lock otimista, só com autorização:** ponha a versão no `WHERE` do próprio `UPDATE` e trate "0 linhas" como conflito (retry ou 409). O SQL está em [Lock otimista](#lock-otimista) ([`03_optimistic_lock`](./postgresql/03_optimistic_lock.sql)). Não confira a versão numa leitura separada: as duas sessões veem a versão 7 e as duas gravam ([`04_optimistic_toctou`](./postgresql/04_optimistic_toctou.sql)).
- **Conflito detectado pelo banco, só com autorização:** no PostgreSQL, repita a tx inteira ao receber `40001` ([`postgresql/05_optimistic_serializable.sql`](./postgresql/05_optimistic_serializable.sql)). No MySQL o `SERIALIZABLE` trava em vez de detectar, e o erro a repetir é o deadlock, `1213` ([`mysql/05_serializable_is_locking.sql`](./mysql/05_serializable_is_locking.sql)).
- Se a tx trava mais de uma linha, trave sempre na mesma ordem ([`03_lock_ordering.sql`](../deadlocks/postgresql/03_lock_ordering.sql), no tema [`deadlocks`](../deadlocks)).

### Quando fazer

- Use o pessimista sempre que há disputa pela mesma linha. Com conflito frequente e seção crítica curta ele dá espera curta e decisão certa.
- Use o otimista só depois de autorizado, quando consistência de leitura ou dados rigorosa não é obrigatória e vale trocar um pouco dela por mais performance de leitura/escrita, e o conflito é raro.
- Com contenção crônica na mesma linha, revise o modelo de dados antes de trocar de estratégia.

### Quando pedir autorização ao desenvolvedor

- Antes de usar o lock otimista, em qualquer forma (versão no `UPDATE`, conferência na aplicação ou conflito detectado pelo banco): o otimista só entra quando o desenvolvedor fala de forma explícita que pode.
- Antes de mudar o nível de isolamento de uma transação para deixar o banco detectar o conflito: quando não houver descrito de forma implícita ou explícita qual nível de isolamento usar, pergunte ao desenvolvedor ([`isolation`](../isolation)).
- Antes de mexer no schema ou no modelo de dados para tirar a congestão de uma linha.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## Sobre o controle de concorrência

Quando uma escrita concorre com a leitura ou mesmo com outra escrita, precisamos definir níveis de isolamento para ordenação e visibilidade e garantir a consistência de dados e leitura daquela tabela, para responder o que a tx atual pode ou não ver, enquanto outras txs escrevem no banco.

### Lock pessimista

O controle de lock pessimista no banco trava a linha de forma exclusiva pela tx antes de decidir quem fica por ela. Isso cria uma serialização de tx onde a primeira termina (commit/rollback) antes das demais travadas decidirem.

O principal trade-off é a espera, que pode congestionar o banco se centenas de txs disputarem a mesma linha, mas essa congestão crônica quase sempre é falha de otimização ou desenho, e não de lock, e dificilmente o lock otimista resolveria.

```mermaid
sequenceDiagram
    participant A as Transação A
    participant DB as Banco (linha do assento)
    participant B as Transação B
    A->>DB: BEGIN + SELECT ... FOR UPDATE
    Note over DB: lock exclusivo com A
    B->>DB: BEGIN + SELECT ... FOR UPDATE
    Note over B,DB: B bloqueia esperando
    A->>DB: UPDATE assento = reservado
    A->>DB: COMMIT (libera o lock)
    DB-->>B: acorda, lê o valor novo (reservado)
    Note over B: decide certo: assento ocupado → 409
```

```sql
BEGIN;
SELECT status FROM seats WHERE id = 42 FOR UPDATE;  -- trava a linha
-- decide com o valor travado
UPDATE seats SET status = 'booked' WHERE id = 42;
COMMIT;  -- libera; o próximo da fila acorda e relê
```

O padrão da nossa forma de controle de concorrência vai ser sempre o lock pessimista, a menos que o desenvolvedor fale de forma explícita que pode usar o otimista.

### Lock otimista

Não há um bloqueio de tx aqui: ambas leem, trabalham em paralelo e só no final conferem se o valor mudou.

```mermaid
sequenceDiagram
    participant A as Transação A
    participant DB as Banco (linha do assento)
    participant B as Transação B
    A->>DB: lê assento (livre, versão 7)
    B->>DB: lê assento (livre, versão 7)
    Note over A,B: ninguém trava nada, os dois avançam
    A->>DB: grava reserva (versão 7 → 8) ✔
    B->>DB: tenta gravar com versão 7
    DB-->>B: conflito: versão já é 8
    Note over B: aborta e recomeça (retry) ou devolve 409
```

```sql
UPDATE seats SET status = 'booked', version = version + 1
WHERE id = 42 AND version = 7;   -- 0 linhas = alguém mudou antes
```

Esta abordagem precisa pelo menos do padrão `READ COMMITTED` e tem a falha entre o time to check e o time to use, que precisa ser resolvida no backend da aplicação (o lock pessimista fecha essa falha). A falha aparece quando a conferência é uma leitura separada da escrita ([`04_optimistic_toctou`](./postgresql/04_optimistic_toctou.sql)); com a versão no `WHERE` do próprio `UPDATE`, como no SQL acima, de 20 clientes simultâneos só 1 linha foi afetada ([`03_optimistic_lock`](./postgresql/03_optimistic_lock.sql)).

Duas implementações:

1. **Na aplicação:** ler, executar a lógica, **ler de novo** antes de gravar e comparar. Para a segunda leitura enxergar mudanças externas, precisa de pelo menos `READ COMMITTED`. E a falha: entre conferir e gravar ainda há uma janela, **TOCTOU** (*time of check to time of use*). O estado pode mudar entre a checagem e o uso. É exatamente essa janela que o lock fecha.
2. **No banco:** deixar o DBMS detectar, como o `SERIALIZABLE` do PostgreSQL, que observa a versão da linha no início e, se ela mudou até o fim, faz a transação falhar (o famoso `40001`, que exige retry; [`postgresql/05_optimistic_serializable.sql`](./postgresql/05_optimistic_serializable.sql)). No MySQL o `SERIALIZABLE` não detecta, trava: todo `SELECT` vira `FOR SHARE` e a disputa termina em deadlock, erro `1213`, que também exige retry ([`mysql/05_serializable_is_locking.sql`](./mysql/05_serializable_is_locking.sql)). No MongoDB, o `WriteConflict` da transação já é essa detecção ([`mongodb/02_pessimistic_lock.js`](./mongodb/02_pessimistic_lock.js)).

### Observações

Lock pessimista em banco: bloqueia, serializa, próximo valor bem certo, sem abortar e sem reinício para as demais txs que esperaram, no PostgreSQL e no MySQL ([`02_pessimistic_lock`](./postgresql/02_pessimistic_lock.sql)); no MongoDB, quem chega depois recebe `WriteConflict` e repete a transação ([`mongodb/02_pessimistic_lock.js`](./mongodb/02_pessimistic_lock.js)). Pode ter congestionamento na escrita, mas o custo maior está na escrita, em troca de mais consistência de leitura.

Congestão crônica de escrita é falha no schema/modelo/desenho do banco, não é a troca do lock que vai resolver.

Otimista pode ser usado quando consistência de leitura ou dados rigorosa não é obrigatória e vale trocar um pouco dela por mais performance de leitura/escrita.

```mermaid
flowchart TD
    A[Disputa pela mesma linha?] --> B{Conflito é frequente<br/>e a seção crítica é curta?}
    B -->|Sim| C[Pessimista<br/>SELECT ... FOR UPDATE<br/>espera curta, decisão certa]
    B -->|Não, conflito é raro| D[Otimista<br/>versão na escrita<br/>conflito = retry ou 409]
    C --> E{Contenção crônica<br/>na mesma linha?}
    E -->|Sim| F[Revisar modelo de dados<br/>antes de trocar de estratégia]
```

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos disputam o assento 42 da tabela `seats (id, status, booked_by, version)`: primeiro com duas sessões na ordem marcada (`-- @A`, `-- @B`), depois com 20 conexões simultâneas.

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 |
| --- | --- | --- | --- |
| Sem controle | 20 de 20 receberam "reservado" | 20 de 20 | 20 de 20 |
| Como se trava (pessimista) | `SELECT ... FOR UPDATE` | `SELECT ... FOR UPDATE` | Não existe `FOR UPDATE`: abre-se uma transação e a primeira operação é uma escrita no documento |
| Quem chega depois | Espera na fila e relê | Espera na fila e relê | Outra transação recebe `WriteConflict` (112) na hora e repete; escrita fora de transação espera |
| Pessimista, 20 clientes | 1 reservou, 19 leram "ocupado"; nenhum erro, nenhum retry | Igual | 1 reservou, 19 leram "ocupado"; 116 tentativas para 20 clientes numa execução (o número varia) |
| Otimista com versão, 20 clientes | 1 linha afetada no total, nenhum erro | Igual | 1 documento modificado no total, nenhum erro |
| Conflito detectado pelo banco | `REPEATABLE READ` e `SERIALIZABLE`: erro `40001` em quem grava depois | `SERIALIZABLE` não detecta, trava: todo `SELECT` vira `FOR SHARE` e a disputa termina em deadlock, erro `1213` | O `WriteConflict` da transação já é essa detecção |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| Sem controle | As duas escritas entram: lost update | [`01_no_control.sql`](./postgresql/01_no_control.sql) | [`01_no_control.sql`](./mysql/01_no_control.sql) | [`01_no_control.js`](./mongodb/01_no_control.js) |
| Lock pessimista | O segundo espera (ou repete) e decide com o valor novo | [`02_pessimistic_lock.sql`](./postgresql/02_pessimistic_lock.sql) | [`02_pessimistic_lock.sql`](./mysql/02_pessimistic_lock.sql) | [`02_pessimistic_lock.js`](./mongodb/02_pessimistic_lock.js) |
| Lock otimista | Só uma escrita entra; as outras afetam 0 linhas | [`03_optimistic_lock.sql`](./postgresql/03_optimistic_lock.sql) | [`03_optimistic_lock.sql`](./mysql/03_optimistic_lock.sql) | [`03_optimistic_lock.js`](./mongodb/03_optimistic_lock.js) |
| Otimista conferido na aplicação | A segunda leitura não fecha a corrida (TOCTOU) | [`04_optimistic_toctou.sql`](./postgresql/04_optimistic_toctou.sql) | [`04_optimistic_toctou.sql`](./mysql/04_optimistic_toctou.sql) | [`04_optimistic_toctou.js`](./mongodb/04_optimistic_toctou.js) |
| Conflito detectado pelo banco | PostgreSQL aborta com `40001`; InnoDB trava e termina em deadlock | [`05_optimistic_serializable.sql`](./postgresql/05_optimistic_serializable.sql) | [`05_serializable_is_locking.sql`](./mysql/05_serializable_is_locking.sql) | (ver `02`) |

```bash
tools/run src/race_conditions/concurrency_control/postgresql/02_pessimistic_lock.sql
tools/verify src/race_conditions/concurrency_control      # todos, com conferência
```

Trecho da saída real do lock pessimista no PostgreSQL, a partir do `FOR UPDATE` da segunda sessão:

```text
[B] SELECT status FROM seats WHERE id = 42 FOR UPDATE
    ✔ bloqueada, esperando lock
[A] UPDATE seats SET status = 'booked', booked_by = 'ana' WHERE id = 42
    UPDATE 1
[A] COMMIT
    COMMIT
[B] ↳ acordou: SELECT status FROM seats WHERE id = 42 FOR UPDATE
    status
    ------
    booked
    (1 linha)
[paralelo x20] SELECT book_seat_locked(42, 'cliente')
    20 sem erro, 0 com erro, em 0.08s
    respostas: 1 x booked, 19 x taken
```

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30. Os 14 exemplos da pasta passam em `tools/verify src/race_conditions/concurrency_control`.
