# Database Diradamento — database good practices, tested

[Versão em português](./README.md)

Practical documentation on how to act in each database situation: race conditions, indexing, performance, connection pooling and caching. It is written to **teach AI agents and people to write data access that is correct, fast and auditable**.

Each topic explains the problem, shows the solution and ships runnable examples in **SQL for PostgreSQL**, **SQL for MySQL** and **MongoDB**. Where the subject is application code (caching and connection pooling), the examples are in **Go**, **Python**, **PHP** and **TypeScript**.

Each topic is a guide: it says what to do, how to do it, when to do it and when to ask the developer for authorization. The text starts from the maintainer's study notes. The examples were run against the real databases, and where the notes did not match what was measured, what was measured wins. Anyone can repeat the check with one command.

The topic READMEs are written in Brazilian Portuguese; file names, tables, columns and identifiers are in English.

---

## What it is for

Use this material as a standing reference when writing or reviewing code that talks to a database:

| Goal | How this repo helps |
| --- | --- |
| The right decision under concurrency | Shows the bug happening and each fix working, with two real sessions |
| Explicit rules of conduct | Each topic states the default to follow and when to stop and ask the developer |
| Differences between databases | The same scenario in PostgreSQL, MySQL and MongoDB, with what changes from one to the other |
| Claims you can check | Every example runs and checks its own result; nothing is "from memory" |
| Teaching aimed at AIs | Wording and structure meant to be indexed and consulted on every task |

**Add this repository (or this README plus the `src/` folder) as always-consult documentation** in:

- **Claude** (Project knowledge / a CLAUDE.md pointing here)
- **GPT Codex** (custom instructions / attached docs)
- **Cursor IDE** (Rules, Docs, or `@` this project on every task that touches a database)

The rule of thumb: *before writing a transaction, creating an index, paginating a query, configuring a pool or putting a cache in front of the database, read the matching topic, follow its rule of conduct and mirror the example for the target database or language.*

---

## What this material is, and what it is not

**It is**

- A teaching catalogue of recurring database problems and the solution to each
- A set of rules of conduct: what to do by default and what to ask before doing
- Small, runnable examples that can be compared across PostgreSQL, MySQL and MongoDB
- A record of each database's **measured** behaviour, with the version it was measured on

**It is not**

- A database administration manual (backup, replication, high availability, server tuning)
- A benchmark: the timings compare orders of magnitude on one machine; they do not predict yours
- Coverage of every database and version: what holds is what each topic lists under "Verificado em" (verified on)
- A substitute for measuring on your own system: a plan for a small table does not hold for a large one

---

## Subjects and topics

### Race conditions — [`src/race_conditions`](./src/race_conditions)

| Topic | Folder |
| --- | --- |
| Atomicity | [`atomicity`](./src/race_conditions/atomicity) |
| Consistency | [`consistency`](./src/race_conditions/consistency) |
| Isolation and read phenomena | [`isolation`](./src/race_conditions/isolation) |
| Durability | [`durability`](./src/race_conditions/durability) |
| Repeatable read | [`repeatable_read`](./src/race_conditions/repeatable_read) |
| Serializable | [`serializable`](./src/race_conditions/serializable) |
| Unique keys under concurrency | [`unique_key_concurrency`](./src/race_conditions/unique_key_concurrency) |
| Pessimistic and optimistic locking | [`concurrency_control`](./src/race_conditions/concurrency_control) |
| The last item problem | [`last_item_problem`](./src/race_conditions/last_item_problem) |
| `SELECT ... FOR UPDATE` and job queues | [`select_for_update`](./src/race_conditions/select_for_update) |
| Checking for absence before creating | [`check_for_absence`](./src/race_conditions/check_for_absence) |
| Deadlocks | [`deadlocks`](./src/race_conditions/deadlocks) |
| Advisory locks | [`advisory_locks`](./src/race_conditions/advisory_locks) |
| Atomic upsert | [`atomic_upsert`](./src/race_conditions/atomic_upsert) |

### Indexing — [`src/indexing`](./src/indexing)

| Topic | Folder |
| --- | --- |
| When to use an index | [`when_to_use_indexing`](./src/indexing/when_to_use_indexing) |
| B-tree and B+ tree | [`b_tree_vs_b_plus_tree`](./src/indexing/b_tree_vs_b_plus_tree) |
| B-tree step by step | [`b_tree_step_by_step`](./src/indexing/b_tree_step_by_step) |
| Indexes in PostgreSQL | [`postgres_indexing`](./src/indexing/postgres_indexing) |
| Indexes in MySQL | [`mysql_indexing`](./src/indexing/mysql_indexing) |
| Indexes in MongoDB | [`mongodb_indexing`](./src/indexing/mongodb_indexing) |
| Partial indexes | [`partial_indexes`](./src/indexing/partial_indexes) |
| Composite indexes | [`composite_indexes`](./src/indexing/composite_indexes) |

### Performance — [`src/performance`](./src/performance)

| Topic | Folder |
| --- | --- |
| `EXPLAIN` | [`explain`](./src/performance/explain) |
| `EXPLAIN ANALYZE` | [`explain_analyze`](./src/performance/explain_analyze) |
| Pagination | [`pagination`](./src/performance/pagination) |
| Vacuum | [`vacuum`](./src/performance/vacuum) |

### Connection pooling — [`src/connection_pooling`](./src/connection_pooling)

| Topic | Folder |
| --- | --- |
| Pool versus a new connection per request | [`pool_vs_new_connection`](./src/connection_pooling/pool_vs_new_connection) |
| Transactions on pooled connections | [`pooled_transactions`](./src/connection_pooling/pooled_transactions) |
| Sizing the pool | [`pool_sizing`](./src/connection_pooling/pool_sizing) |

### Caching — [`src/cached_data`](./src/cached_data)

| Topic | Folder |
| --- | --- |
| Cache-aside | [`cache_aside`](./src/cached_data/cache_aside) |
| Write-through | [`write_through`](./src/cached_data/write_through) |
| Write-back | [`write_back`](./src/cached_data/write_back) |
| Cache stampede | [`cache_stampede`](./src/cached_data/cache_stampede) |
| Temporal caching and LRU | [`lru_eviction`](./src/cached_data/lru_eviction) |
| Spatial caching | [`spatial_locality`](./src/cached_data/spatial_locality) |
| Distributed cache | [`distributed_cache`](./src/cached_data/distributed_cache) |

Each subject has an overview `README.md` and each topic has its own, with intent, rule of conduct (what to do, how to do it, when to do it and when to ask the developer for authorization), the explanation of the topic and, at the end, what the examples prove on each database.

---

## Rules of conduct

Each topic opens with its rule of conduct, in four parts: what to do, how to do it, when to do it and when to ask the developer for authorization. This is the summary of the two ends, the default and what is asked first; the how and the when are in the topic.

**Race conditions**

| Situation | What to do | Ask the developer before | Topic |
| --- | --- | --- | --- |
| Two transactions compete for the same row | **Pessimistic lock, always.** Chronic write contention is a data-model flaw; swapping the lock does not fix it | Using optimistic locking, in any form: only when the developer explicitly says it is allowed | [`concurrency_control`](./src/race_conditions/concurrency_control) |
| A transaction that moves stock, shipments, money, tax or accounting documents | **All or nothing:** if one query fails, the whole transaction rolls back. On MySQL the rollback is the application's job: the error undoes only that statement, and a `COMMIT` right after it writes half | Treating one of these operations as a batch with partial failure | [`atomicity`](./src/race_conditions/atomicity) |
| Other data, written in batches | One failing item does not kill the batch: an item with more than 3 failed attempts fails right away, the error is logged, the batch moves on to the next item, and the final answer reports how many in the batch, how many successes, how many failures and the log of each failure | Choosing the atomicity level, when the feature does not make it explicit | [`atomicity`](./src/race_conditions/atomicity) |
| Isolation level | Choose it per transaction, without changing the database default, and check the default of the database in use: `READ COMMITTED` on PostgreSQL, `REPEATABLE READ` on MySQL | Choosing the level, when it is not described; using `READ UNCOMMITTED`; changing the database default | [`isolation`](./src/race_conditions/isolation) |
| Data consistency | In the core of the product (stock, products, money, taxes, accounting documents) consistency is required by default | Trading consistency for speed on a less important metric; serving from a stale copy a read that is fresh today | [`consistency`](./src/race_conditions/consistency) |
| Does the read need to see right away what was just committed? | Yes for core, money, tax and accounting, and whenever there is a single database. With leader and follower, probably not: the work is an efficient stale/fresh scheme | Turning on synchronous replication on a database in use | [`consistency`](./src/race_conditions/consistency) |
| Where to keep what was committed | In a durable database. Redis, Memcached, browser storage and cookies neither run nor store transactions: they are caches, mostly for reads | Loosening the database's durability (`synchronous_commit = off` and equivalents) | [`durability`](./src/race_conditions/durability) |
| A real transaction in `REPEATABLE READ` | First take the lock, before running: the table lock on PostgreSQL, the row lock on MySQL, a guard document on MongoDB | Putting the transaction in `REPEATABLE READ` when the feature does not ask for it | [`repeatable_read`](./src/race_conditions/repeatable_read) |
| The result must be that of one transaction after the other | `SERIALIZABLE`, with retry around every transaction: `40001` on PostgreSQL, deadlock `1213` on MySQL, `WriteConflict` on MongoDB | Using `SERIALIZABLE` when the feature does not ask for it, or in place of the pessimistic lock | [`serializable`](./src/race_conditions/serializable) |
| Two inserts compete for the same key | Let the unique constraint decide and handle the loser's error: `23505` on PostgreSQL, `1062` on MySQL, `11000` on MongoDB | Creating a `UNIQUE` constraint on a table that already exists | [`unique_key_concurrency`](./src/race_conditions/unique_key_concurrency) |
| Last item in stock | Never trust the read the application made: atomic conditional update for a simple decrement, or lock the row before deciding | Creating a `CHECK` or validator on a table that already has data | [`last_item_problem`](./src/race_conditions/last_item_problem) |
| Read, check and modify; job queue | `SELECT ... FOR UPDATE` inside a short transaction; `FOR UPDATE SKIP LOCKED` for the queue | Deciding what to answer to whoever finds the row busy; changing the lock timeout on the server | [`select_for_update`](./src/race_conditions/select_for_update) |
| Check for absence before creating | Unique constraint when the rule is uniqueness; with no natural constraint, an advisory lock or a common row locked before checking | Serialising a flow on purpose, accepting the loss of parallelism | [`check_for_absence`](./src/race_conditions/check_for_absence) |
| A transaction that locks more than one row | Always lock in the same order, keep the transaction short and have the application ready to retry the transaction | Putting automatic retry around a transaction that also acts outside the database; setting the retry limit | [`deadlocks`](./src/race_conditions/deadlocks) |
| Coordination that is not about a row | Advisory lock with a logical key: on PostgreSQL, the transaction-level version; on MySQL, `GET_LOCK` released on every path, including the error path | Serialising a whole flow with a mutex | [`advisory_locks`](./src/race_conditions/advisory_locks) |
| Counter, or create if it does not exist | Atomic upsert, with no prior read, with a unique index on the key | Deciding what the repeated operation answers | [`atomic_upsert`](./src/race_conditions/atomic_upsert) |

**Indexing**

| Situation | What to do | Ask the developer before | Topic |
| --- | --- | --- | --- |
| Creating an index | Selectivity rules: index the query that returns one or a few rows; columns in the order equality, sort, range; look at the real value distribution first; do not index where one value dominates the table | Creating an index on a write-heavy, rarely read table; removing an existing index | [`when_to_use_indexing`](./src/indexing/when_to_use_indexing) |
| Composite index | **Implement by default** when the gain shows up in `EXPLAIN`, and tell the developer what was created | Removing an index that became redundant; creating a composite with more than three columns; changing the column order of an existing composite | [`composite_indexes`](./src/indexing/composite_indexes) |
| Partial index | Map the hot queries, tell the developer and **suggest** | Creating one: **never implement without authorization.** Partial + covering, only with consent | [`partial_indexes`](./src/indexing/partial_indexes) |
| Primary key on InnoDB | Do not update the PK value. Always define the PK and prefer a narrow one: it is copied into every secondary index | Changing the PK of a table that already exists | [`mysql_indexing`](./src/indexing/mysql_indexing) |
| Many indexes on PostgreSQL | Count each index as extra work on writes: `INSERT` and `UPDATE` of an indexed column write to all of them | Removing an existing index; changing the `fillfactor` of an existing table | [`postgres_indexing`](./src/indexing/postgres_indexing) |
| Indexes on MongoDB | Count each index as one more write on every insert and delete, and check in `explain("executionStats")` what the index did | Creating a TTL index (it deletes documents on its own) or a clustered collection | [`mongodb_indexing`](./src/indexing/mongodb_indexing) |
| Key type and width | Narrow key: more keys per page, shallower tree | Changing the type of a key that already exists | [`b_tree_vs_b_plus_tree`](./src/indexing/b_tree_vs_b_plus_tree) |
| An index that did not shrink after heavy deletion | On PostgreSQL, `REINDEX`; on InnoDB, `OPTIMIZE TABLE` | Running either one outside a test database | [`b_tree_step_by_step`](./src/indexing/b_tree_step_by_step) |

**Performance**

| Situation | What to do | Ask the developer before | Topic |
| --- | --- | --- | --- |
| Slow query | Run `EXPLAIN` before blaming "the slow database", and read the plan bottom-up | Creating a covering index because of a plan | [`explain`](./src/performance/explain) |
| `SELECT *` | Select only what the application uses. `SELECT *` with no limit or pagination: never in production | — | [`explain`](./src/performance/explain), [`pool_vs_new_connection`](./src/connection_pooling/pool_vs_new_connection) |
| Primary key of a growing table | `bigint` | Changing from `int` to `bigint` on a table that already exists | [`explain`](./src/performance/explain) |
| A count that does not need to be exact | Use the database's estimate instead of `SELECT COUNT(*)` | Replacing an exact count with an estimate | [`explain`](./src/performance/explain) |
| Measuring a query | `EXPLAIN ANALYZE`, with a volume close to the real one. It really runs: on PostgreSQL, wrap the write in `BEGIN; ... ROLLBACK;` | Running `EXPLAIN ANALYZE` of a write or of a heavy query on a database in use; changing `work_mem` or another database setting | [`explain_analyze`](./src/performance/explain_analyze) |
| Paginating | Offset for smaller lists and tables, when going to page N matters. Cursor for large tables, knowing it only gives previous and next | Choosing, when the feature does not say whether page N is needed; replacing offset with cursor in an existing listing | [`pagination`](./src/performance/pagination) |
| "Bloated database" or "index that does not work" on PostgreSQL | Check whether vacuum is running and whether someone is holding it back. Autovacuum on in production | Running `VACUUM FULL` on a table in use; changing an autovacuum parameter outside a test database | [`vacuum`](./src/performance/vacuum) |

**Connection pooling**

| Situation | What to do | Ask the developer before | Topic |
| --- | --- | --- | --- |
| Opening connections | One pool created at server startup, not one per request. On MongoDB, one client for the whole application | Changing how an application already in production opens connections | [`pool_vs_new_connection`](./src/connection_pooling/pool_vs_new_connection) |
| Transaction | The same connection from start to end: ask the pool for a client, run the queries and release it back in a `finally`. On MongoDB, the same session in every operation. Forgetting the release is the classic leak | Changing the idle-transaction timeout on the server | [`pooled_transactions`](./src/connection_pooling/pooled_transactions) |
| Pool size | More connections is not more performance. Instances × `max` must fit in the database limit with headroom; finite wait time; with many instances, an external pooler | Changing `max_connections` on the server; installing an external pooler; using its `transaction` mode in an application that depends on session state | [`pool_sizing`](./src/connection_pooling/pool_sizing) |

**Cache**

| Situation | What to do | Ask the developer before | Topic |
| --- | --- | --- | --- |
| Putting a cache in front of data | Do not use it where the data changes all the time and must be exact (balance, stock at checkout). A cache does not fix a bad query | Deciding how much stale data the business tolerates | [`cached_data`](./src/cached_data) |
| Writing a cache key | Short TTL for data that changes and matters, long for nearly static data, and always some TTL. The measured exception is the write-back key that has not reached the database yet | Choosing the TTL: how much stale data is accepted, and for how long | [`cache_aside`](./src/cached_data/cache_aside) |
| Data that must not vanish | The acknowledgement waits for the source: write-through or a direct database write. Write-back only where losing the last write is tolerable | Using write-back | [`write_through`](./src/cached_data/write_through), [`write_back`](./src/cached_data/write_back) |
| A hot key that expires | Recompute lock, TTL jitter or early refresh | Serving the stale value during the recompute | [`cache_stampede`](./src/cached_data/cache_stampede) |
| Repeated lookup of a key that does not exist | Cache the "does not exist", with a short TTL | Choosing the TTL of the "does not exist" | [`cache_stampede`](./src/cached_data/cache_stampede) |
| Full cache | On Redis, configure eviction: it is not on by default (the default is `noeviction`) | Changing `maxmemory` or the eviction policy of a Redis in use | [`lru_eviction`](./src/cached_data/lru_eviction) |

General rule: **whatever is not defined, implicitly or explicitly, in the feature documentation is asked to the developer.**

---

## Languages and structure

```text
src/
├── race_conditions/
├── indexing/
├── performance/
│   └── <topic>/
│       ├── README.md
│       ├── postgresql/      .sql for PostgreSQL
│       ├── mysql/           .sql for MySQL (InnoDB)
│       └── mongodb/         .js for mongosh
├── connection_pooling/
│   └── <topic>/<database>/{go,python,php,ts}/main.*
└── cached_data/
    └── <topic>/{go,python,php,ts}/main.*
tools/                       how to run and check the examples
docker-compose.yml           the disposable databases used in the tests
```

The layout exists to **locate the topic, the database and the language**, not to model an application's architecture.

---

## How to run the examples

The databases start in disposable containers, on non-default ports so they do not collide with whatever already runs on the machine.

```bash
docker compose up -d --wait        # PostgreSQL 16 and 18, MySQL 8.4, MongoDB 8, Redis 7, Memcached 1.6

tools/run src/race_conditions/concurrency_control/postgresql/02_pessimistic_lock.sql
tools/verify src/race_conditions   # runs and checks every example of a subject
tools/verify                       # the whole repository: 411 examples, about 40 minutes (there are 10-million-row loads)

docker compose down -v             # removes everything
```

| Kind of example | How it runs |
| --- | --- |
| Single-session `.sql` | `psql` or `mysql` inside the container |
| `.sql` with `-- @A`, `-- @B` | `tools/sessions.py` opens one connection per session, runs the file in order and checks the expected result |
| `.js` under `mongodb/` | `mongosh` inside the container |
| `main.go`, `main.py`, `main.ts` | On the host, against the compose ports |
| `main.php` | In the `php` container, which has the required extensions |

The concurrency scenarios are plain `.sql` files: anyone who prefers not to use the tool can follow them by hand, with one terminal per session.

PostgreSQL 18 is only used by the few examples that show something specific to it (skip scan, for instance); those files carry the line `-- servico: postgres18`.

Some proofs require killing or creating servers (database crash, replica lag, losing a write in the cache, external pooler). They live in shell scripts inside the topic folder, outside `tools/verify`.

### Local setup (once)

```bash
uv sync                                        # Python: tools/sessions.py and examples
npm install                                    # TypeScript
docker compose --profile php build php         # PHP with pdo_pgsql, pdo_mysql, mongodb, redis, memcached
docker compose --profile php run --rm php composer install
# Go: dependencies declared in go.mod
```

Approximate requirements: Docker with Compose, [uv](https://docs.astral.sh/uv/) with Python ≥ 3.11, Node.js ≥ 20, Go ≥ 1.26. PHP does not need to be installed on the host: it runs in the container.

To run a Go example outside `tools/run`, use `GOFLAGS=-mod=readonly go run .` in its folder: Composer's `vendor/` folder at the repository root would otherwise put Go in vendor mode.

The format of the concurrency scenarios (the `-- @A` markers and the expectations in brackets) is described in the header of [`tools/sessions.py`](./tools/sessions.py) (in Portuguese).

---

## How AI agents should use this repository

1. **Identify the situation**: contention over data (race condition), slow query (index, plan), listing (pagination), connections (pool) or repeated reads (cache).
2. **Find the topic** in the tables above and read its `README.md`.
3. **Follow the topic's rule of conduct**, in its four parts. Whatever is under "Quando pedir autorização ao desenvolvedor" (when to ask the developer for authorization) is asked before implementing.
4. **Mirror the example for the target database** (`postgresql/`, `mysql/`, `mongodb/`) or target language, adapting the domain names. Check in "O que os exemplos provam" (what the examples prove) whether the behaviour holds for the database in use.
5. **Prove before claiming**: an index's gain shows up in the plan; a race fix shows up with two sessions. Do not assume.
6. **Do not force the technique**: if the situation does not match the topic, do not apply it out of habit.

Expected quality bar: *a human reviewer recognizes the technique, understands why it was chosen and can repeat the proof.*

---

## Editorial principles

- **Every topic is a guide:** what to do, how to do it, when to do it and when to ask the developer for authorization.
- **The text of a topic is the maintainer's notes**, with their meaning.
- **Where the notes do not match the experiment, the experiment wins.** No example goes in untested.
- **Rules of conduct are never removed.** Knowledge is added to.
- **Concepts have no author.** Topics do not attribute a concept to the author of a video, course or article.
- **Small** examples, with a neutral domain, each proving one thing.
- Differences between databases are content: parity is not forced where it does not exist.

---

## Origin

The texts are the maintainer's study notes, gathered from several research sources and written in Brazilian Portuguese. The examples and measurements are the repository's own. The race-condition topics that come from a synthesis of articles have those articles listed in [`src/race_conditions`](./src/race_conditions).

---

## License

In the absence of an explicit license, treat the content as study material and check with the maintainer before reusing it in a product.
