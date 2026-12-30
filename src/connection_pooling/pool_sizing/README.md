# Dimensionar o pool — Connection pooling

## Intenção

*Escolher quantas conexões o pool pode abrir e quanto uma requisição espera por uma livre, de modo que a fila se forme na aplicação, e não dentro do banco.*

---

## Regra de conduta

### O que fazer

- **Dimensione `max`: mais conexão não é mais performance.** Dezenas costumam bastar por instância da aplicação, e o total (instâncias × `max`) precisa caber no `max_connections` do banco com folga.
- **Trate a fila como feature.** Quando o pool satura, deixe as requisições esperarem no cliente, que é o lugar certo, porque o banco continua trabalhando no ritmo dele. Ponha `connectionTimeoutMillis` finito: ele transforma espera infinita em erro tratável e em sinal de saturação para monitorar.
- **Com serverless ou muitas instâncias, ponha um pooler externo** (PgBouncer em modo `transaction`, ou o pooler do provedor) entre aplicação e banco: cada instância tem seu pool e a soma explode.
- **Não espere que o pool conserte query lenta.** Ele elimina o custo de conectar, não o de executar: query de 2 s continua de 2 s, só chega mais rápido ao banco para demorar lá.

### Como fazer

- **Achar o tamanho.** Aplique a mesma carga a pools de tamanhos crescentes e fique no ponto em que a vazão para de subir, como fazem os `main` desta pasta ([`postgresql/go/main.go`](./postgresql/go/main.go)). Nos exemplos esse ponto ficou depois de 10 a 20 conexões no PostgreSQL e no MySQL e em 2 no MongoDB, com 7 núcleos divididos entre banco e cliente: repita a medição com a carga real da aplicação.
- **Conferir a conta instâncias × `max`.** Leia o limite no servidor: `SHOW max_connections` no PostgreSQL (100, das quais `superuser_reserved_connections` = 3 são só de superusuário), `SELECT @@max_connections` no MySQL (151) e `db.serverStatus().connections` no MongoDB, onde o limite é `current + available` ([`postgresql/01_server_limits.sql`](./postgresql/01_server_limits.sql), [`mysql/01_server_limits.sql`](./mysql/01_server_limits.sql), [`mongodb/01_server_limits.js`](./mongodb/01_server_limits.js)).
- **Limitar o tamanho.** `max` no `pg`, `connectionLimit` no `mysql2`, `MaxConns` no `pgxpool`, `max_size` no `psycopg_pool` e `maxPoolSize` no MongoDB, cujo padrão é 100, dez vezes o do `pg` e do `mysql2`. No `database/sql` chame `SetMaxOpenConns`: sem ele não há limite, e 20 consultas simultâneas abriram 20 conexões ([`mysql/go/main.go`](./mysql/go/main.go)).
- **Limitar a espera e tratar o erro.** `connectionTimeoutMillis` no `pg` (`Error: timeout exceeded when trying to connect`), `timeout` no `psycopg_pool` (`PoolTimeout`) e `waitQueueTimeoutMS` no MongoDB; em Go, o prazo do `context` (`context deadline exceeded`; trecho de [`postgresql/go/main.go`](./postgresql/go/main.go)). O `mysql2` não limita por tempo, só pelo tamanho da fila, com `queueLimit` (`POOL_ENQUEUELIMIT`; [`mysql/ts/main.ts`](./mysql/ts/main.ts)).

  ```go
  			patience, cancel := context.WithTimeout(ctx, 500*time.Millisecond) // só para esperar a conexão
  			conn, err := pool.Acquire(patience)
  			cancel()
  			if err != nil {
  				outcomes <- err.Error()
  				return
  			}
  			defer conn.Release()
  ```

- **Pôr o pooler externo.** PgBouncer em modo `transaction` com `default_pool_size = 5`: 200 conexões de cliente foram atendidas por 5 do PostgreSQL ([`postgresql/_pgbouncer_demo.sh`](./postgresql/_pgbouncer_demo.sh), fora do `tools/verify`).

### Quando fazer

- Faça a conta instâncias × `max` ao criar o pool e sempre que o número de instâncias mudar.
- Não aumente o pool para ganhar vazão: pool grande demais só transfere a fila para dentro do banco, onde ela é mais cara. No PostgreSQL e no MySQL o pool de 100 atendeu o mesmo que o de 10, ou de 4% a 10% menos; no PHP com PostgreSQL, 40% menos.
- No PHP clássico, dimensione o número de processos que atendem requisições: não há pool nem fila no cliente. Com 3 processos e 9 requisições HTTP, o banco viu no máximo 3 conexões, e as 9 foram atendidas ([`postgresql/php/main.php`](./postgresql/php/main.php)).
- Trate a recusa do banco como sinal de que a conta estourou: `53300` no PostgreSQL e `1040` no MySQL. O MongoDB não avisa: aceita a conexão e a fecha, e a aplicação vê erro de rede ([`mongodb/01_server_limits.js`](./mongodb/01_server_limits.js)).

### Quando pedir autorização ao desenvolvedor

- Antes de mudar `max_connections` (ou o limite equivalente) no servidor de banco, ou `max` e o tempo de espera do pool de uma aplicação em produção.
- Antes de instalar um pooler externo entre a aplicação e o banco, ou de contratar o do provedor: é o caminho para serverless e muitas instâncias, mas é um serviço novo na infraestrutura.
- Antes de usar o modo `transaction` do pooler numa aplicação que depende de estado de sessão fora de transação, como um `SET`: nesse modo o estado vaza entre clientes ([`postgresql/_pgbouncer_demo.sh`](./postgresql/_pgbouncer_demo.sh)). Revise com o desenvolvedor o que a aplicação faz na sessão.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## Sobre dimensionar o pool

Complementos práticos:

- **Dimensionar `max`:** mais conexão não é mais performance. Cada conexão no PostgreSQL é um processo com memória própria (no MySQL, uma thread: [`mysql/01_server_limits.sql`](./mysql/01_server_limits.sql)); dezenas costumam bastar por instância da aplicação, e o total (instâncias × `max`) precisa caber no `max_connections` do banco com folga. Pool grande demais só transfere a fila para dentro do banco, onde ela é mais cara.

  > Complemento, medido em [`postgresql/go/main.go`](./postgresql/go/main.go), com 100 requisições simultâneas: por consulta, o pool de 10 teve 13,6 ms de espera no pool e 1,6 ms no banco; o de 100, 0,0 ms no pool e 13,3 ms no banco. A soma, que é o que a requisição espera, quase não muda de 10 conexões em diante.

- **Fila é feature:** quando o pool satura, requisições esperam no cliente, que é o lugar certo, porque o banco continua trabalhando no ritmo dele. `connectionTimeoutMillis` finito transforma espera infinita em erro tratável (e sinal de saturação para monitorar).

  > Complemento, medido em [`postgresql/ts/main.ts`](./postgresql/ts/main.ts), com 6 requisições de 300 ms num pool de 2 e `connectionTimeoutMillis` 500: o servidor viu 2 conexões da aplicação, 4 requisições foram atendidas e 2 desistiram depois de 500 ms na fila, com um erro que a aplicação consegue tratar (`Error: timeout exceeded when trying to connect`).

- **Serverless/muitas instâncias:** cada instância tem seu pool e a soma explode. Aí entra um pooler externo (PgBouncer em modo `transaction`, ou o pooler do provedor) entre aplicação e banco. No modo `transaction` a conexão do servidor só é do cliente enquanto a transação dura, e estado de sessão fora de transação vaza entre clientes: o cliente B, que não fez `SET`, leu `myapp.tenant = 'cliente A'` ([`postgresql/_pgbouncer_demo.sh`](./postgresql/_pgbouncer_demo.sh)).

  > Complemento, medido em [`postgresql/_pgbouncer_demo.sh`](./postgresql/_pgbouncer_demo.sh), que fica fora do `tools/verify`: um PgBouncer 1.26.2 em modo `transaction` atendeu 200 conexões de cliente com 5 conexões do PostgreSQL.

- Pool não conserta query lenta: ele elimina o custo de **conectar**, não o de executar. Query de 2 s continua de 2 s: só chega mais rápido ao banco para demorar lá.

---

## O que os exemplos provam

Complemento ao texto acima, que fala de PostgreSQL e da biblioteca `pg`. Em PostgreSQL, MySQL e MongoDB, com Go, Python, PHP e TypeScript, os exemplos leem os padrões da biblioteca instalada, saturam um pool de 2, abrem conexões até o banco recusar e aplicam a mesma carga (100 requisições simultâneas, 1.000 consultas) a pools de 1 a 100 conexões.

| | PostgreSQL 16 | MySQL 8.4 | MongoDB 8 |
| --- | --- | --- | --- |
| Limite de conexões | `max_connections` = 100 | `max_connections` = 151 | `current + available` em `serverStatus().connections`: 1.638 neste container |
| O que é uma conexão para o servidor | Um processo | Uma thread (`thread_handling` = `one-thread-per-connection`) | Uma thread |
| Vagas reservadas | `superuser_reserved_connections` = 3 | Uma conexão além do limite para administradores: `root` abriu 152 | Não há |
| Erro ao estourar | SQLSTATE `53300`: `sorry, too many clients already` | Erro `1040` (`ER_CON_COUNT_ERROR`): `Too many connections` | Não há erro de limite: o servidor aceita a conexão e a fecha. O cliente recebe erro de rede (`MongoNetworkError: connection ... closed`), e `connections.rejected` sobe |
| Onde ver as conexões | `pg_stat_activity` | `SHOW STATUS LIKE 'Threads_connected'`; `performance_schema.processlist` | `db.serverStatus().connections` |
| A vazão para de subir | Depois de 10 a 20 conexões | Depois de 10 a 20 conexões | Com 2 conexões: fica perto de 1.200 consultas por segundo até 100 |
| Espera no pool mais tempo no banco, por consulta, de 10 conexões em diante (Go) | De 13 a 15 ms | De 32 a 37 ms | De 76 a 80 ms |
| Tempo da consulta dentro do banco, do pool de 1 ao de 100 (Go) | De 0,8 a 13,3 ms | De 1,7 a 37,4 ms | De 1,2 a 75,1 ms |

Os padrões de cada biblioteca, lidos da biblioteca instalada em tempo de execução:

| Biblioteca | Tamanho máximo | Espera por conexão livre |
| --- | --- | --- |
| `pg` 8.23 (Node, PostgreSQL) | `max` = 10 | `connectionTimeoutMillis`: não definido, espera para sempre |
| `mysql2` 3.27 (Node, MySQL) | `connectionLimit` = 10 | Não há limite de tempo. `waitForConnections` = true e `queueLimit` = 0: fila sem limite de tamanho |
| `mongodb` 6.22 (Node) | `maxPoolSize` = 100 | `waitQueueTimeoutMS` = 0: espera para sempre |
| `pgxpool`, pgx 5.14 (Go, PostgreSQL) | `MaxConns` = o maior entre 4 e o número de CPUs (7 nesta máquina) | Não há parâmetro: vale o prazo do `context` |
| `database/sql`, Go 1.27 (MySQL) | `SetMaxOpenConns`: 0 = **sem limite**. Depois de 20 consultas simultâneas, o pool guardou 2 conexões e fechou 18 | Não há parâmetro: vale o prazo do `context` |
| `mongo-driver` 2.11 (Go) | `SetMaxPoolSize` = 100 | Não há parâmetro: vale o prazo do `context` |
| `psycopg_pool` 3.3 (Python, PostgreSQL) | `max_size` = None, o que o iguala a `min_size` = 4 | `timeout` = 30 s, sempre finito |
| `pymongo` 4.20 (Python) | `maxPoolSize` = 100 | `waitQueueTimeoutMS` = None: espera para sempre |
| PyMySQL 1.2 (Python), PDO (PHP 8.4) e extensão `mongodb` 2.6 (PHP) | Não há pool. No PDO é uma conexão por objeto; na extensão `mongodb`, `maxPoolSize` é aceito e não muda nada | |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| O que o servidor diz | Limite, conexões abertas e estado de cada uma; no MongoDB, o que acontece ao estourar | [`01_server_limits.sql`](./postgresql/01_server_limits.sql) | [`01_server_limits.sql`](./mysql/01_server_limits.sql) | [`01_server_limits.js`](./mongodb/01_server_limits.js) |
| Go | Padrões da biblioteca, fila, limite do servidor e a curva | [`main.go`](./postgresql/go/main.go) | [`main.go`](./mysql/go/main.go) | [`main.go`](./mongodb/go/main.go) |
| Python | Idem | [`main.py`](./postgresql/python/main.py) | [`main.py`](./mysql/python/main.py) | [`main.py`](./mongodb/python/main.py) |
| PHP | O mesmo roteiro, com processos no lugar do pool | [`main.php`](./postgresql/php/main.php) | [`main.php`](./mysql/php/main.php) | [`main.php`](./mongodb/php/main.php) |
| TypeScript | Padrões da biblioteca, fila, limite do servidor e a curva | [`main.ts`](./postgresql/ts/main.ts) | [`main.ts`](./mysql/ts/main.ts) | [`main.ts`](./mongodb/ts/main.ts) |
| Pooler externo | 200 clientes em 5 conexões; o que muda no modo `transaction` | [`_pgbouncer_demo.sh`](./postgresql/_pgbouncer_demo.sh) (fora do `tools/verify`) | | |

Os `main` do MongoDB não têm a parte do limite do servidor: ela está no `01_server_limits.js`. O roteiro do pooler externo sobe um PgBouncer avulso na rede do compose, roda [`_pgbouncer_demo.py`](./postgresql/_pgbouncer_demo.py) e o remove.

```bash
tools/run src/connection_pooling/pool_sizing/postgresql/go/main.go
tools/verify src/connection_pooling/pool_sizing      # todos, com conferência
src/connection_pooling/pool_sizing/postgresql/_pgbouncer_demo.sh
```

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30, com Go 1.27.2 (pgx 5.14.1, go-sql-driver/mysql 1.11.0, mongo-driver 2.11.0), Python 3.14.8 (psycopg 3.3.11, psycopg_pool 3.3.4, PyMySQL 1.2.4, pymongo 4.20.3), PHP 8.4.29 (PDO e extensão mongodb 2.6.0) e Node.js 24.21.0 (pg 8.23.1, mysql2 3.27.0, mongodb 6.22.0). Os 15 exemplos da pasta passam em `tools/verify src/connection_pooling/pool_sizing`. O exemplo do pooler externo, fora do `tools/verify`, rodou com PgBouncer 1.26.2 (imagem `edoburu/pgbouncer`).

Tempos e vazões são a mediana de 3 execuções, com os bancos em Docker na mesma máquina do cliente e 7 núcleos compartilhados entre o banco, o cliente e outras cargas. A variação de uma execução para outra chegou a 40% nos pools maiores: vale a forma da curva, não o valor de cada número. O pooler do provedor e um pooler externo para MySQL ou MongoDB não foram verificados. A orientação sobre query lenta não tem exemplo na pasta.
