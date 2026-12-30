# Durabilidade — Race conditions

## Intenção

*Garantir que uma transação confirmada continue existindo depois de uma queda, e não entregar essa responsabilidade a um armazenamento que não a assume.*

---

## Regra de conduta

### O que fazer

- Persista as transações commitadas em um banco de dados durável e não volátil.
- Não execute nem armazene transações em Redis, Memcached, storage, cookies do browser. Eles são usados para cachear leitura, e principalmente leitura, delegando ao banco quando seus dados estão stale além do TTL permitido.
- Cacheie de forma eficiente os dados que podem ser cacheados, sem que isso implique necessariamente em txs novas no banco (cookies de preferência e mapa de navegação são um bom exemplo).

### Como fazer

- **Confira que o banco está no padrão durável:** `synchronous_commit = on` no PostgreSQL, `innodb_flush_log_at_trx_commit = 1` no MySQL e write concern `w: "majority"` no MongoDB. Nesse padrão o `COMMIT` só responde com o registro sincronizado no disco ([`postgresql/01_commit_reaches_disk.sql`](./postgresql/01_commit_reaches_disk.sql), [`mysql/01_commit_reaches_disk.sql`](./mysql/01_commit_reaches_disk.sql), [`mongodb/01_write_concern.js`](./mongodb/01_write_concern.js)).
- **Não trate a confirmação do cache como commit.** Quatro chaves confirmadas com `OK` pelo Redis e a chave confirmada com `STORED` pelo Memcached sumiram depois de um `SIGKILL` ([`crash_test.sh`](./crash_test.sh), parte 2).
- **Não use o `MULTI`/`EXEC` do Redis como transação.** Não há rollback: com um comando falhando no meio, os outros dois foram aplicados ([`crash_test.sh`](./crash_test.sh), parte 2).
- **No cache de leitura, dê TTL ao dado e volte ao banco quando ele vencer.** O passo a passo está em [`cache_aside`](../../cached_data/cache_aside).

A conferência do padrão no PostgreSQL, de [`postgresql/01_commit_reaches_disk.sql`](./postgresql/01_commit_reaches_disk.sql):

```sql
-- @app [valor on]  o padrão: durabilidade completa
SHOW synchronous_commit;
```

No MySQL, de [`mysql/01_commit_reaches_disk.sql`](./mysql/01_commit_reaches_disk.sql):

```sql
-- @app [valor 1]  o padrão: durabilidade completa
SELECT @@innodb_flush_log_at_trx_commit;
```

No MongoDB, de [`mongodb/01_write_concern.js`](./mongodb/01_write_concern.js):

```js
const defaults = db.adminCommand({ getDefaultRWConcern: 1 }).defaultWriteConcern;
const majorityJournals = rs.conf().writeConcernMajorityJournalDefault;
const interval = db.adminCommand({ getParameter: 1, journalCommitInterval: 1 }).journalCommitInterval;
print(`    write concern padrão: w=${defaults.w}; majority espera o journal: ${majorityJournals}; journalCommitInterval: ${interval} ms`);
check(defaults.w === "majority" && majorityJournals === true, "por padrão a escrita só é confirmada depois do journal");
```

### Quando fazer

- Banco durável: em toda transação commitada. Nos três bancos, depois do `SIGKILL`, a linha commitada estava lá e a da transação que ficou sem commit não ([`crash_test.sh`](./crash_test.sh), parte 1).
- Cache (Redis, Memcached, storage, cookies do browser): para leitura, e para os dados que podem ser cacheados sem tx nova no banco, como cookies de preferência e mapa de navegação.
- Não conte com a garantia fora do padrão durável. Com `synchronous_commit = off` no PostgreSQL e `j: false` no MongoDB, transações já confirmadas se perderam na queda: 13 e 45 numa execução ([`crash_test.sh`](./crash_test.sh), parte 3).

### Quando pedir autorização ao desenvolvedor

- Antes de afrouxar a durabilidade do banco: `synchronous_commit = off` no PostgreSQL, `innodb_flush_log_at_trx_commit` em `2` ou `0` no MySQL (o ajuste é global), `j: false` ou `w: 0` no MongoDB.
- Quando a feature não diz se um dado pode ser cacheado, nem qual é o TTL permitido para ele.
- Antes de rodar `crash_test.sh`: ele mata e sobe de novo os containers `postgres`, `mysql`, `mongodb`, `redis` e `memcached` do projeto compose em uso.
- No que este tema não define, vale a regra geral do repositório: o que não estiver definido, de forma implícita ou explícita, na documentação da feature se pergunta ao desenvolvedor.

---

## Sobre a durabilidade

Transações commitadas precisam ser persistidas em um banco de dados durável e não volátil.

> Complemento, medido em [`crash_test.sh`](./crash_test.sh), parte 1: o roteiro commita uma linha, deixa outra transação aberta e mata o processo do banco com `SIGKILL`. Nos três bancos, na volta, a linha commitada estava lá e a da transação aberta não.

Redis, Memcached, storage, cookies do browser não podem executar e armazenar transações. Eles são usados para cachear leitura, e principalmente leitura, delegando ao banco quando seus dados estão stale além do TTL permitido.

> Complemento, medido em [`crash_test.sh`](./crash_test.sh), parte 2: quatro chaves gravadas no Redis e confirmadas com `OK` sumiram depois da queda; com a configuração do `docker-compose.yml` (`save 3600 1 300 100 60 10000`, sem AOF), só voltou a chave que tinha entrado num snapshot feito com `SAVE`. A chave confirmada com `STORED` pelo Memcached sumiu, e no `MULTI`/`EXEC` do Redis um `INCR` num texto falhou e os dois `DECR` em volta ficaram aplicados.

Dados que podem ser cacheados devem ser cacheados de forma eficiente, sem que isso implique necessariamente em txs novas no banco (cookies de preferência e mapa de navegação são um bom exemplo).

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos conferem se a confirmação do `COMMIT` espera o disco, no padrão e com a durabilidade afrouxada. O roteiro `crash_test.sh` mata o processo de cada banco e de cada cache com `SIGKILL`, sobe de novo e confere o que ficou.

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 | Redis 7 (config. do compose) | Memcached 1.6 |
| --- | --- | --- | --- | --- | --- |
| Confirmado e depois `SIGKILL` | Sobrevive | Sobrevive | Sobrevive | Perdido, salvo o que entrou no último snapshot | Perdido |
| Transação aberta e depois `SIGKILL` | Some | Some | Some | — | — |
| Evidência de que o `COMMIT` espera o disco | Ao voltar do `COMMIT`, o registro já está sincronizado (`on_disk = True`) | 100 transações, 145 fsyncs do redo log (de 120 a 157 em quatro medições) | 100 escritas, 103 sincronizações do journal (`w: majority`) e 100 (`j: true`) | — | — |
| Com o ajuste afrouxado | `synchronous_commit = off`: ao voltar do `COMMIT`, o registro ainda não está no disco (`on_disk = False`) | `innodb_flush_log_at_trx_commit = 2`: 3 fsyncs em 100 transações (de 0 a 5); `0`: 4 (de 2 a 10) | `j: false`: 0 sincronizações em 100 escritas; `w: 1` sozinho: 1 | — | — |
| Escopo do ajuste | Por sessão ou por transação (`SET LOCAL`) | Global: `SET SESSION innodb_flush_log_at_trx_commit` é recusado com o erro `1229` | Por operação (write concern) | — | — |
| Confirmadas e perdidas ao matar o processo no meio de uma sequência de escritas | `on`: 0. `off`: 13 | `1`: 0. `2`: 0. `0`: 0 | `j: true`: 0. `j: false`: 45 | — | — |
| Erro que passa em silêncio | — | — | `w: 0`: um insert com `_id` repetido falha no servidor e o cliente não é avisado | Comando com erro dentro de `MULTI`/`EXEC` não desfaz os outros | — |

As contagens são de uma execução e variam. Em três execuções do teste de queda, a perda com `synchronous_commit = off` foi de 71, 0 e 13 transações confirmadas; com `j: false`, de 11, 119 e 45 escritas. Nas configurações duráveis (`on`, `1`, `j: true`) a perda foi 0 em todas. O `SIGKILL` mata o processo, não a máquina: o que o MySQL com `2` ou `0` perde numa queda do sistema operacional ou de energia não foi verificado aqui.

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| O `COMMIT` espera o disco | No padrão, a confirmação só volta com o registro sincronizado; o ajuste afrouxado devolve a confirmação antes | [`01_commit_reaches_disk.sql`](./postgresql/01_commit_reaches_disk.sql) | [`01_commit_reaches_disk.sql`](./mysql/01_commit_reaches_disk.sql) | [`01_write_concern.js`](./mongodb/01_write_concern.js) |
| Teste de queda | O que sobrevive a um `SIGKILL` em cada banco e em cada cache | [`crash_test.sh`](./crash_test.sh) | (mesmo roteiro) | (mesmo roteiro) |

```bash
tools/run src/race_conditions/durability/postgresql/01_commit_reaches_disk.sql
tools/verify src/race_conditions/durability      # os três exemplos, com conferência
src/race_conditions/durability/crash_test.sh     # derruba e sobe os containers do laboratório
```

`crash_test.sh` não entra em `tools/verify`, porque mata containers: ele usa `docker compose kill -s SIGKILL` nos serviços `postgres`, `mysql`, `mongodb`, `redis` e `memcached` do projeto compose em uso, sobe cada um de novo e confere o que ficou. Leva alguns minutos. Trecho da saída real dele, na parte dos caches:

```text
[redis] chaves gravadas e servidor morto
    ✔ 4 chaves gravadas e confirmadas com OK
    ✔ depois da queda: nenhuma chave
[redis] só volta o que estava no último snapshot
    ✔ a chave gravada antes do SAVE voltou
    ✔ a chave gravada depois do SAVE se perdeu
[memcached] chave gravada e servidor morto
    ✔ chave gravada e confirmada com STORED
    ✔ a chave está lá
    ✔ depois da queda: a leitura não devolve nada
```

## Verificado em

PostgreSQL 16.15, MySQL 8.4.13 (InnoDB), MongoDB 8.3.18, Redis 7.4.12 e Memcached 1.6.47, em 2026-12-30. Os 3 exemplos da pasta passam em `tools/verify src/race_conditions/durability`; `crash_test.sh` foi executado à parte (três vezes), contra os containers do `docker-compose.yml`.
