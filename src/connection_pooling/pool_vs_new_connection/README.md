# Pool × conexão nova — Connection pooling

## Intenção

*Manter conexões abertas e emprestá-las a cada requisição, em vez de abrir e fechar uma a cada vez, para não pagar de novo o custo de conectar.*

---

## Regra de conduta

### O que fazer

- Crie **um** objeto `Pool` na subida do servidor, não por requisição. No MongoDB o cliente é o pool: crie um `MongoClient` para a aplicação inteira.
- Não gerencie conexão nenhuma na aplicação: chame `pool.query(sql)` e deixe o pool escolher uma conexão livre, executar e devolvê-la ao conjunto. Se todas estiverem ocupadas, a requisição espera uma liberar.
- Não abra e feche uma conexão a cada requisição: cada uma paga o custo inteiro de estabelecimento + teardown, mesmo que a query em si seja trivial.
- Nunca mande `SELECT *` sem limite/paginação para produção: é a pior query possível.

### Como fazer

- **Node.js.** `new Pool({ max, connectionTimeoutMillis, idleTimeoutMillis })` uma vez e `pool.query(sql)` em cada requisição: o código e a tabela dos três parâmetros estão em [Jeito com pool](#jeito-com-pool-conexões-prontas-reusadas). No MySQL, `mysql.createPool({ ...config, connectionLimit: 10 })` ([`mysql/ts/main.ts`](./mysql/ts/main.ts)).
- **Go.** No PostgreSQL, um `pgxpool.Pool` (trecho de [`postgresql/go/main.go`](./postgresql/go/main.go)). No MySQL o `database/sql` já é um pool: crie um `*sql.DB` para a aplicação inteira e chame `SetMaxOpenConns`, porque `sql.Open` e `db.Close` a cada requisição fizeram 1.000 consultas virarem 1.000 conexões ([`mysql/go/main.go`](./mysql/go/main.go)).

  ```go
  // Pool com no máximo maxConns conexões.
  func newPool(ctx context.Context, url string, maxConns int32) *pgxpool.Pool {
  	config, err := pgxpool.ParseConfig(url)
  	must(err)
  	config.MaxConns = maxConns
  	pool, err := pgxpool.NewWithConfig(ctx, config)
  	must(err)
  	return pool
  }
  ```

- **Python.** No PostgreSQL, um `psycopg_pool.ConnectionPool`, e cada uso num bloco `with pool.connection()` (trecho de [`postgresql/python/main.py`](./postgresql/python/main.py)). O PyMySQL não traz pool: o exemplo escreve um `MiniPool` mínimo no próprio arquivo ([`mysql/python/main.py`](./mysql/python/main.py)).

  ```python
  # Jeito com pool: UM pool, criado na subida da aplicação, nunca por requisição.
  pool = ConnectionPool(CONNINFO, max_size=10, kwargs={"autocommit": True}, open=True)
  pool.wait()  # espera as min_size conexões iniciais ficarem prontas
  pool_backends: set[int] = set()
  start = time.perf_counter()
  for i in range(1, QUERIES + 1):
      with pool.connection() as conn:  # pega uma conexão livre, executa e devolve
          pool_backends.add(conn.execute(QUERY, [i]).fetchone()[1])
  ```

- **PHP.** Não há pool na aplicação. O que elimina o custo de conectar é `PDO::ATTR_PERSISTENT`, que guarda uma conexão por processo e a reusa entre requisições (trecho de [`postgresql/php/main.php`](./postgresql/php/main.php)). Ela não é um pool: dois objetos `PDO` persistentes vivos ao mesmo tempo são a mesma conexão, e 3 processos abriram 3 conexões.

  ```php
  function connect(string $dsn, bool $persistent = false): PDO
  {
      return new PDO($dsn, 'lab', 'lab', [PDO::ATTR_PERSISTENT => $persistent]);
  }
  ```

- **MongoDB.** Um `MongoClient` (em Go, `mongo.Client`) com `maxPoolSize`, criado uma vez ([`mongodb/ts/main.ts`](./mongodb/ts/main.ts), [`mongodb/python/main.py`](./mongodb/python/main.py), [`mongodb/go/main.go`](./mongodb/go/main.go)). No PHP a extensão guarda uma conexão por processo e a reusa por padrão ([`mongodb/php/main.php`](./mongodb/php/main.php)).

### Quando fazer

- Use o pool em toda aplicação que fica no ar atendendo requisições: pagar o custo de conectar a cada requisição é desperdício. Nos exemplos, abrir e fechar custou de 4 a 25 vezes o tempo da mesma consulta numa conexão reusada, e 1.000 consultas viraram 1.000 conexões no servidor.
- Com mais razão quando o banco é remoto ou na nuvem: cada estabelecimento paga latência de rede de verdade e a diferença cresce. Os exemplos medem só banco local.
- Com mais razão no PostgreSQL: abrir conexão nele custou de 2,5 a 8 vezes mais do que no MySQL, conforme a linguagem.
- No MongoDB, nunca crie um cliente dentro do tratamento da requisição: para 1.000 consultas, o servidor aceitou cerca de 2.000 conexões no Node e 3.000 no Python e no Go, porque cada cliente abre também as de monitoramento.

### Quando pedir autorização ao desenvolvedor

- Antes de trocar a forma como uma aplicação que já está no ar abre conexões (passar a usar pool, ligar `PDO::ATTR_PERSISTENT`): muda quantas conexões o banco vê e por quanto tempo elas ficam abertas.
- Antes de acrescentar ao projeto uma biblioteca de pool, quando o driver em uso não traz uma (caso do PyMySQL).
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## Jeito antigo: abrir e fechar a cada request

Cada `GET /all` cria um `Client` novo, conecta, executa o `SELECT`, fecha a conexão e responde. Funciona, mas cada requisição paga o custo inteiro de estabelecimento + teardown, mesmo que a query em si seja trivial. (Aparte: `SELECT *` sem limite/paginação é a pior query possível, nunca em produção.)

```mermaid
sequenceDiagram
    participant App
    participant DB as PostgreSQL
    loop a cada requisição
        App->>DB: TCP handshake + auth (caro)
        App->>DB: SELECT ...
        DB-->>App: linhas
        App->>DB: fecha a conexão (caro)
    end
```

## Jeito com pool: conexões prontas, reusadas

Cria-se **um** objeto `Pool` na subida do servidor, não por requisição. A aplicação não gerencia conexão nenhuma: chama `pool.query(sql)` e o pool escolhe uma conexão livre, executa e a devolve ao conjunto. Se todas estiverem ocupadas, a requisição **espera** uma liberar.

Os três parâmetros que o exemplo configura:

| Parâmetro | O que controla | Padrão |
|---|---|---|
| `max` | Máximo de conexões que o pool cria | 10 |
| `connectionTimeoutMillis` | Quanto esperar por uma conexão livre antes de desistir | 0 = espera para sempre |
| `idleTimeoutMillis` | Quanto tempo uma conexão ociosa vive antes de ser destruída (libera memória/file descriptor) | ~10 s |

```js
const { Pool } = require('pg');
const pool = new Pool({ max: 20, connectionTimeoutMillis: 0, idleTimeoutMillis: 10000 });

// query avulsa: o pool escolhe a conexão
const { rows } = await pool.query('SELECT * FROM employees');
```

> Complemento, medido em [`pool_sizing/postgresql/ts/main.ts`](../pool_sizing/postgresql/ts/main.ts): os padrões lidos da biblioteca `pg` instalada são `max` 10, `idleTimeoutMillis` 10000 e `connectionTimeoutMillis` não definido, o que dá espera sem limite. Os padrões das outras bibliotecas estão em [`pool_sizing`](../pool_sizing).

Detalhe a ressaltar: o Node é single-threaded, mas não bloqueante. Ele gerencia as N conexões do pool concorrentemente, sem travar a thread.

> Complemento, medido em [`postgresql/ts/main.ts`](./postgresql/ts/main.ts): 50 consultas disparadas de uma vez num pool de 5. As 50 responderam, e o servidor as atendeu com 5 conexões.

```mermaid
flowchart LR
    subgraph App["Aplicação Node"]
        R1[Request 1] --> P
        R2[Request 2] --> P
        R3[Request 3] --> P
        P[Pool: até max conexões]
    end
    P --> C1[(Conexão 1)]
    P --> C2[(Conexão 2)]
    P --> C3[(Conexão N)]
    C1 --> DB[(PostgreSQL)]
    C2 --> DB
    C3 --> DB
```

## Os números

O teste: 1.000 requisições em cada abordagem, banco local, média por requisição:

| Abordagem | Média |
|---|---|
| Abrir/fechar por request | ~40 ms |
| Pool | ~19 ms |

Quase **50% mais rápido**, e isso com banco local, onde o handshake é barato. Com banco remoto/na nuvem, cada estabelecimento paga latência de rede de verdade e a diferença cresce. Foram 1.000 conexões TCP criadas e destruídas no jeito antigo contra reuso no pool. No MongoDB, onde o jeito antigo é um cliente por requisição, foram cerca de 2.000 no Node e 3.000 no Python e no Go, porque cada cliente abre também conexões de monitoramento ([`mongodb/ts/main.ts`](./mongodb/ts/main.ts), [`mongodb/python/main.py`](./mongodb/python/main.py), [`mongodb/go/main.go`](./mongodb/go/main.go)).

> Complemento, medido nos `main` desta pasta, que não têm a camada HTTP e medem só o trecho que fala com o banco: no PostgreSQL, a média por consulta ficou entre 6,35 e 9,40 ms abrindo e fechando e entre 0,30 e 0,42 ms no pool, conforme a linguagem. As 1.000 consultas do jeito antigo foram atendidas por 1.000 conexões diferentes do servidor; as do pool, por 1 (por 4 no `psycopg_pool`, que abre 4 na subida e as usa em rodízio).

---

## O que os exemplos provam

Complemento ao texto acima, que trata de PostgreSQL com Node.js. Os exemplos repetem o teste das 1.000 consultas em PostgreSQL, MySQL e MongoDB, com Go, Python, PHP e TypeScript. Cada resposta traz o identificador da conexão que a atendeu no servidor, e o programa confere quantas conexões diferentes cada jeito usou.

| | PostgreSQL 16 | MySQL 8.4 | MongoDB 8 |
| --- | --- | --- | --- |
| Identificador da conexão no servidor | `pg_backend_pid()` | `CONNECTION_ID()` | `connectionId`, que o servidor devolve no `hello` e os drivers informam em cada comando |
| "Sem pool" quer dizer | Uma conexão por requisição | Uma conexão por requisição | Um `MongoClient` por requisição: o cliente **é** o pool |
| Conexões que o servidor aceitou no jeito antigo, para 1.000 consultas | 1.000 | 1.000 | Cerca de 2.000 no Node e de 3.000 no Python e no Go: além da conexão do pool, cada cliente abre as de monitoramento. No PHP, 1.000 |

Média por consulta, na mediana de 3 execuções, com 1.000 consultas triviais (uma linha, pela chave primária), uma depois da outra:

| | PostgreSQL: abrir e fechar | PostgreSQL: pool | MySQL: abrir e fechar | MySQL: pool | MongoDB: um cliente por consulta | MongoDB: um cliente |
| --- | --- | --- | --- | --- | --- | --- |
| Go | 6,35 ms | 0,30 ms | 0,98 ms | 0,24 ms | 2,86 ms | 0,31 ms |
| Python | 9,40 ms | 0,37 ms | 3,78 ms | 0,32 ms | 6,60 ms | 0,52 ms |
| PHP | 7,86 ms | 0,31 ms | 1,01 ms | 0,27 ms | 1,44 ms | 0,22 ms |
| TypeScript | 8,79 ms | 0,42 ms | 1,63 ms | 0,35 ms | 3,83 ms | 0,48 ms |

Na linha do PHP, a coluna "pool" é a conexão persistente (`PDO::ATTR_PERSISTENT` e a persistência padrão da extensão do MongoDB), porque o PHP não tem pool na aplicação. No mesmo processo, 1.000 `new PDO` deram 1.000 conexões sem persistência e 1 com ela. Na linha do Python com MySQL, o pool é o `MiniPool` do exemplo, porque o PyMySQL não traz pool.

Os 12 exemplos contam a mesma história: 1.000 consultas de cada jeito, com a contagem das conexões do servidor, e 50 consultas simultâneas num pool de 5. Em PHP, no lugar dessa última parte entram as medições da conexão persistente.

| Linguagem | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- |
| Go | [`main.go`](./postgresql/go/main.go) (`pgx.Connect` × `pgxpool`) | [`main.go`](./mysql/go/main.go) (`sql.Open` por consulta × um `sql.DB`) | [`main.go`](./mongodb/go/main.go) (um `mongo.Client` por consulta × um só) |
| Python | [`main.py`](./postgresql/python/main.py) (`psycopg.connect` × `psycopg_pool`) | [`main.py`](./mysql/python/main.py) (`pymysql.connect` × `MiniPool`) | [`main.py`](./mongodb/python/main.py) (um `MongoClient` por consulta × um só) |
| PHP | [`main.php`](./postgresql/php/main.php) (`new PDO` × `ATTR_PERSISTENT`) | [`main.php`](./mysql/php/main.php) (`new PDO` × `ATTR_PERSISTENT`) | [`main.php`](./mongodb/php/main.php) (sem e com a persistência da extensão) |
| TypeScript | [`main.ts`](./postgresql/ts/main.ts) (`pg.Client` × `pg.Pool`) | [`main.ts`](./mysql/ts/main.ts) (`createConnection` × `createPool`) | [`main.ts`](./mongodb/ts/main.ts) (um `MongoClient` por consulta × um só) |

```bash
tools/run src/connection_pooling/pool_vs_new_connection/postgresql/ts/main.ts
tools/verify src/connection_pooling/pool_vs_new_connection      # todos, com conferência
```

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30, com Go 1.27.2 (pgx 5.14.1, go-sql-driver/mysql 1.11.0, mongo-driver 2.11.0), Python 3.14.8 (psycopg 3.3.11, psycopg_pool 3.3.4, PyMySQL 1.2.4, pymongo 4.20.3), PHP 8.4.29 (PDO e extensão mongodb 2.6.0) e Node.js 24.21.0 (pg 8.23.1, mysql2 3.27.0, mongodb 6.22.0). Os 12 exemplos da pasta passam em `tools/verify src/connection_pooling/pool_vs_new_connection`.

Os tempos foram medidos com os bancos em Docker, na mesma máquina do cliente (7 núcleos, WSL2), que estava em uso por outras cargas. Tempo varia de máquina para máquina e de execução para execução. Os ~40 ms e ~19 ms do texto são médias por requisição à API REST e não têm exemplo executável na pasta. Banco remoto não foi medido.
