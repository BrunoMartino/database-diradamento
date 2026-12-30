# Transação no pool — Connection pooling

## Intenção

*Reservar uma conexão do pool do início ao fim da transação e devolvê-la sempre, porque consulta avulsa pode cair em qualquer conexão.*

---

## Regra de conduta

### O que fazer

- Use `pool.query` só para query avulsa, sem importar qual conexão executa.
- Para uma **transação** (várias queries que precisam ser atômicas), use a **mesma** conexão do início ao fim: peça um cliente ao pool, trave-o para você, execute as queries e libere-o de volta. No MongoDB, use a mesma **sessão** em todas as operações.
- Nunca esqueça o release: é o vazamento clássico. No PostgreSQL e no MySQL o pool esvazia e tudo trava esperando conexão; no MongoDB a transação fica aberta no servidor e prende os documentos que tocou.
- Libere num `finally` (`defer` em Go, `with` em Python), para o cliente voltar ao pool dê certo ou dê errado. Na transferência que falha no meio, o `ROLLBACK` desfez o débito e o pool ficou com 0 clientes em uso ([`postgresql/ts/main.ts`](./postgresql/ts/main.ts)).
- Nunca mande `BEGIN`, `UPDATE` e `ROLLBACK` como consultas avulsas ao pool: cada uma pode cair numa conexão diferente. Medido: o `UPDATE` rodou fora da transação e, depois do `ROLLBACK`, a conta 1 ficou com saldo 0, não 100 ([`postgresql/ts/main.ts`](./postgresql/ts/main.ts)).

### Como fazer

- **Node.js.** Com `pg`: `pool.connect()`, `ROLLBACK` no `catch` e `client.release()` no `finally`; o código está em [Transação: pegue um cliente dedicado](#transação-pegue-um-cliente-dedicado). Com `mysql2`: `pool.getConnection()`, `beginTransaction()`, `commit()` ou `rollback()`, e `connection.release()` no `finally` ([`mysql/ts/main.ts`](./mysql/ts/main.ts)).
- **Go.** `pool.Begin(ctx)` no `pgxpool` e `db.BeginTx(ctx, nil)` no `database/sql` entregam uma transação presa a uma conexão. O `defer tx.Rollback` faz o papel do `finally`, e a função termina com `tx.Commit` (trecho de [`postgresql/go/main.go`](./postgresql/go/main.go); MySQL em [`mysql/go/main.go`](./mysql/go/main.go)).

  ```go
  func transfer(pool *pgxpool.Pool, from, to, amount int) ([]int, error) {
  	tx, err := pool.Begin(ctx) // pega uma conexão só para esta transação
  	if err != nil {
  		return nil, err
  	}
  	defer tx.Rollback(ctx) // sem isto, o pool seca; depois do Commit não faz nada
  ```

- **Python.** Um bloco só: `with pool.connection()` com `with conn.transaction()` dentro; o `with` devolve a conexão, com ou sem erro (trecho de [`postgresql/python/main.py`](./postgresql/python/main.py)). O pool não tem consulta avulsa: não espalhe `BEGIN`, `UPDATE` e `ROLLBACK` por três blocos, porque cada bloco é uma devolução.

  ```python
  def transfer(source: int, target: int, amount: int) -> list[int]:
      """Transfere e devolve as conexões do servidor que executaram cada comando."""
      with pool.connection() as conn:  # uma conexão só para esta transação; o with a devolve, com ou sem erro
          with conn.transaction():  # BEGIN; COMMIT ao sair, ROLLBACK se o bloco lançar
              sql = "UPDATE pool_accounts SET balance = balance + %s WHERE id = %s RETURNING pg_backend_pid()"
              debit = conn.execute(sql, [-amount, source])
              credit = conn.execute(sql, [amount, target])
              if credit.rowcount != 1:
                  raise LookupError(f"conta {target} não existe")
              return [debit.fetchone()[0], credit.fetchone()[0]]
  ```

- **PHP.** Não há pool nem cliente para devolver: use um objeto `PDO` só em todo o código da requisição, com `beginTransaction()`, `commit()` e `rollBack()` no `catch` ([`postgresql/php/main.php`](./postgresql/php/main.php), [`mysql/php/main.php`](./mysql/php/main.php)). Um segundo `new PDO` é outra conexão: o `UPDATE` feito por ele fica fora da transação.
- **MongoDB.** Abra uma sessão, passe `{ session }` em **toda** operação da transação e chame `endSession()` no `finally` (trecho de [`mongodb/ts/main.ts`](./mongodb/ts/main.ts); também [`mongodb/go/main.go`](./mongodb/go/main.go), [`mongodb/python/main.py`](./mongodb/python/main.py) e [`mongodb/php/main.php`](./mongodb/php/main.php)). A operação que esquece a sessão roda fora da transação.

  ```ts
    const session = client.startSession();
    try {
      // withTransaction confirma no fim, aborta se a função lançar e repete em erro transitório
      await session.withTransaction(async () => {
        await accounts.updateOne({ _id: from }, { $inc: { balance: -amount } }, { session });
        const credit = await accounts.updateOne({ _id: to }, { $inc: { balance: amount } }, { session });
        if (credit.matchedCount !== 1) throw new Error(`conta ${to} não existe`);
      });
    } finally {
      await session.endSession(); // sem isto, a sessão e a transação ficam abertas no servidor
    }
  ```

### Quando fazer

- Query avulsa (`pool.query`): quando é um comando só e não importa qual conexão o executa.
- Cliente dedicado: sempre que várias queries precisam ser atômicas.
- Cliente dedicado também quando um comando depende do que outro deixou na sessão: estado de sessão é da conexão. Com a conexão persistente do PHP, o `SET` de uma requisição ficou para a seguinte ([`postgresql/php/main.php`](./postgresql/php/main.php)).
- Libere em todo caminho, sem contar com o servidor: só o MongoDB encerra por padrão a transação esquecida, aos 60 s. No PostgreSQL `idle_in_transaction_session_timeout` vem desligado, e no MySQL só há `wait_timeout`, de 28.800 s ([`postgresql/01_forgotten_transaction.sql`](./postgresql/01_forgotten_transaction.sql), [`mysql/01_forgotten_transaction.sql`](./mysql/01_forgotten_transaction.sql), [`mongodb/01_forgotten_transaction.js`](./mongodb/01_forgotten_transaction.js)).

### Quando pedir autorização ao desenvolvedor

- Antes de ligar ou mudar, no servidor, o tempo limite de transação parada (`idle_in_transaction_session_timeout`, `wait_timeout`, `transactionLifetimeLimitSeconds`): é configuração do banco, não da feature.
- Antes de encerrar à mão uma sessão parada com transação aberta num banco em uso.
- Antes de decidir quais comandos entram na mesma transação, quando a documentação da feature não diz o que precisa ser atômico.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## Transação: pegue um cliente dedicado

`pool.query` serve para query avulsa, sem importar qual conexão executa. Para uma **transação** (várias queries que precisam ser atômicas) é preciso a **mesma** conexão do início ao fim no PostgreSQL e no MySQL: pede-se um cliente ao pool, trava-se ele para você, executam-se as queries e **libera-se** de volta. No MongoDB a transação pertence à sessão, não à conexão: abre-se uma sessão, passa-se `{ session }` em toda operação e encerra-se a sessão no fim; os dois `update` de uma transação passaram por conexões diferentes do pool e ela valeu inteira ([`mongodb/ts/main.ts`](./mongodb/ts/main.ts)). Esquecer o release é o vazamento clássico: no PostgreSQL e no MySQL o pool esvazia e tudo trava esperando conexão. No MongoDB, esquecer de encerrar a sessão não seca o pool, mas deixa a transação aberta no servidor e prende os documentos que ela tocou ([`mongodb/ts/main.ts`](./mongodb/ts/main.ts)).

> Complemento, medido em [`postgresql/ts/main.ts`](./postgresql/ts/main.ts): com `BEGIN`, `UPDATE` e `ROLLBACK` enviados como consultas avulsas ao pool, o `UPDATE` rodou em outra conexão, fora da transação. Depois do `ROLLBACK`, a conta 1 ficou com saldo 0, não 100.

```js
const client = await pool.connect();
try {
  await client.query('BEGIN');
  await client.query('UPDATE accounts SET balance = balance - 100 WHERE id = 1');
  await client.query('UPDATE accounts SET balance = balance + 100 WHERE id = 2');
  await client.query('COMMIT');
} catch (e) {
  await client.query('ROLLBACK');
  throw e;
} finally {
  client.release(); // sem isto, o pool seca
}
```

> Complemento, medido em [`postgresql/ts/main.ts`](./postgresql/ts/main.ts): num pool de 2 com dois clientes pegos e nunca devolvidos, o pedido seguinte falha depois de 300 ms quando `connectionTimeoutMillis` é 300 (`Error: timeout exceeded when trying to connect`). Sem tempo de espera, ele continuava na fila depois de 500 ms e só foi atendido quando um cliente foi devolvido.

---

## O que os exemplos provam

Complemento ao texto acima, que trata de PostgreSQL com Node.js. Os exemplos fazem uma transferência de 100 entre contas de `pool_accounts` em PostgreSQL, MySQL e MongoDB, com Go, Python, PHP e TypeScript, e conferem os saldos e o identificador da conexão que executou cada comando. Para o erro aparecer sempre, outra requisição ocupa a conexão que recebeu o `BEGIN` antes de o `UPDATE` chegar.

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 |
| --- | --- | --- | --- |
| A que a transação pertence | À conexão | À conexão | À sessão lógica (`ClientSession`), não à conexão |
| O erro equivalente | `BEGIN` e `UPDATE` em conexões diferentes | Igual | Operação enviada sem `{ session }` no meio da transação |
| Estrago medido | Depois do `ROLLBACK`, a conta 1 ficou com saldo 0, não 100 | Igual | Depois do `abortTransaction`, a conta 1 ficou com saldo 0, não 100 |
| Comandos de uma transação em conexões diferentes do pool | Não existe: seria outra transação | Igual | Funciona: os dois `update` de uma transação passaram por conexões diferentes e ela valeu inteira |
| Esquecer de devolver | Seca o pool | Seca o pool | Não seca o pool (sessão não segura conexão), mas deixa a transação aberta no servidor |
| Como o servidor mostra a transação esquecida | `pg_stat_activity.state = 'idle in transaction'` | `performance_schema.events_transactions_current` com `STATE = 'ACTIVE'` numa conexão em `Sleep` | `serverStatus().transactions.currentOpen` e `$currentOp` com `idleSessions` |
| Quem precisa de uma linha presa por ela | Espera | Espera | Escrita comum espera (com `maxTimeMS` 300, desistiu com `MaxTimeMSExpired`, 50); outra transação recebe `WriteConflict` (112) na hora |
| Rede de proteção do servidor | `idle_in_transaction_session_timeout`, desligado por padrão (0). Ligado, o servidor derruba a sessão parada, e o cliente recebe o SQLSTATE `25P03` no comando seguinte | Não tem tempo limite para transação parada; só `wait_timeout`, que fecha qualquer conexão ociosa (28.800 s por padrão) | `transactionLifetimeLimitSeconds`: toda transação é abortada aos 60 s, por padrão |

O que cada biblioteca faz com uma conexão devolvida com transação aberta. O `UPDATE` fora da transação aconteceu nas seis que têm pool:

| Biblioteca | Conexão devolvida com transação aberta |
| --- | --- |
| `pg` (TypeScript, PostgreSQL) | Volta ao pool como está, `idle in transaction`. De duas escritas avulsas seguintes, uma se perdeu |
| `mysql2` (TypeScript, MySQL) | Volta ao pool como está. De duas escritas avulsas seguintes, uma se perdeu |
| `pgxpool` (Go, PostgreSQL) | O pgxpool **fecha** a conexão em vez de devolvê-la: não sobra transação pendurada |
| `database/sql` (Go, MySQL) | Volta ao pool como está. De duas escritas avulsas seguintes, uma se perdeu |
| `psycopg_pool` (Python, PostgreSQL) | O bloco fecha a transação ao sair (`COMMIT` se não houve erro): não sobra transação pendurada |
| PyMySQL (Python, MySQL) | Não traz pool. O `MiniPool` do exemplo faz `rollback` do que ficou aberto: foi escrito assim |
| PDO (PHP) | Não há pool. O processo que termina sem `commit` fecha a conexão, e o servidor desfaz a transação. Com `PDO::ATTR_PERSISTENT`, dois objetos com o mesmo DSN são a mesma conexão e a mesma transação |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| A transação esquecida, vista do servidor | Como o servidor mostra a transação parada, quem espera por ela e a rede de proteção de cada banco, com o tempo baixado para 2 s | [`01_forgotten_transaction.sql`](./postgresql/01_forgotten_transaction.sql) | [`01_forgotten_transaction.sql`](./mysql/01_forgotten_transaction.sql) | [`01_forgotten_transaction.js`](./mongodb/01_forgotten_transaction.js) |
| Go | O erro, a forma certa e o vazamento | [`main.go`](./postgresql/go/main.go) | [`main.go`](./mysql/go/main.go) | [`main.go`](./mongodb/go/main.go) |
| Python | Idem | [`main.py`](./postgresql/python/main.py) | [`main.py`](./mysql/python/main.py) | [`main.py`](./mongodb/python/main.py) |
| PHP | O erro com duas conexões, a forma certa e o destino da transação esquecida | [`main.php`](./postgresql/php/main.php) | [`main.php`](./mysql/php/main.php) | [`main.php`](./mongodb/php/main.php) |
| TypeScript | O erro, a forma certa e o vazamento | [`main.ts`](./postgresql/ts/main.ts) | [`main.ts`](./mysql/ts/main.ts) | [`main.ts`](./mongodb/ts/main.ts) |

```bash
tools/run src/connection_pooling/pooled_transactions/postgresql/ts/main.ts
tools/verify src/connection_pooling/pooled_transactions      # todos, com conferência
```

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30, com Go 1.27.2 (pgx 5.14.1, go-sql-driver/mysql 1.11.0, mongo-driver 2.11.0), Python 3.14.8 (psycopg 3.3.11, psycopg_pool 3.3.4, PyMySQL 1.2.4, pymongo 4.20.3), PHP 8.4.29 (PDO e extensão mongodb 2.6.0) e Node.js 24.21.0 (pg 8.23.1, mysql2 3.27.0, mongodb 6.22.0). Os 15 exemplos da pasta passam em `tools/verify src/connection_pooling/pooled_transactions`.
