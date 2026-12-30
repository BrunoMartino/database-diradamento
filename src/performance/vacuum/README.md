# Vacuum — Performance

## Intenção

*Entender o que o banco faz com as versões antigas das linhas depois de `UPDATE` e `DELETE`, saber se essa faxina está em dia e o que devolve espaço em disco.*

---

## Regra de conduta

### O que fazer

- Antes de culpar "o banco inchado" ou "o índice que não funciona", olhe se a faxina está passando e se alguém está segurando a porta.
- Deixe o autovacuum ligado em produção. Nos experimentos ele ficou desligado na tabela só para o resultado não depender da hora em que ele passa.
- Em tabela grande, baixe o fator por tabela: 20% é proporcional ao tamanho, e na tabela de 200M são 40 milhões de linhas mortas antes de o autovacuum se mexer.
- Não deixe transação esquecida: uma única trava a limpeza do banco.

### Como fazer

- **Ver a saúde.** Consulte `pg_stat_user_tables` (`n_dead_tup`, `last_autovacuum`, `last_autoanalyze`) e `age(relfrozenxid)`, pelo [roteiro de leitura](#como-ler-a-saúde-do-vacuum).
- **Achar quem segura o vacuum.** Rode a consulta em `pg_stat_activity` do [Experimento 3](#experimento-3--transação-aberta-segura-o-vacuum). Os suspeitos: sessão `idle in transaction`, slot de replicação abandonado e prepared transaction que ninguém fechou ([`postgresql/06_open_transaction_holds_vacuum.sql`](./postgresql/06_open_transaction_holds_vacuum.sql)).
- **Baixar o gatilho.** `ALTER TABLE grades SET (autovacuum_vacuum_scale_factor = 0.01);`. Com o fator em 1%, uma tabela de 100 mil linhas com 5.000 mortas foi limpa no ciclo seguinte; a igual com o padrão de 20%, não ([`postgresql/01_autovacuum_trigger.sql`](./postgresql/01_autovacuum_trigger.sql)).
- **Devolver espaço.** `VACUUM` libera o espaço para reuso dentro da tabela; `VACUUM FULL` devolve tudo, com a tabela travada, e pede um `VACUUM` comum em seguida, porque deixa o visibility map vazio. Sem travar: `REINDEX CONCURRENTLY` para os índices ([`postgresql/04_bulk_update_vacuum.sql`](./postgresql/04_bulk_update_vacuum.sql)) e a extensão `pg_repack` para a tabela (não verificada nos exemplos).
- **No MySQL e no MongoDB.** No InnoDB quem recolhe é o purge: o sinal de transação esquecida é o history list length, e quem devolve espaço é `OPTIMIZE TABLE` ([`mysql/02_open_transaction_holds_purge.sql`](./mysql/02_open_transaction_holds_purge.sql), [`mysql/01_bulk_write_purge_optimize.sql`](./mysql/01_bulk_write_purge_optimize.sql)). No MongoDB, olhe `freeStorageSize`; quem devolve espaço é o `compact` ([`mongodb/01_bulk_write_reuse_compact.js`](./mongodb/01_bulk_write_reuse_compact.js)).

### Quando fazer

- Olhe a saúde do vacuum em tabela com muita escrita: a performance dela começa por saber se o autovacuum está dando conta.
- Quando um "Index Only Scan" tem `Heap Fetches` alto: é sinal de vacuum atrasado, não de índice ruim. Se o `VACUUM` comum não zerar, porque as linhas mortas estão em menos de 2% das páginas, use `VACUUM (INDEX_CLEANUP ON)` ([`postgresql/05_index_only_visibility_map.sql`](./postgresql/05_index_only_visibility_map.sql)).
- Quando o `rows` do `EXPLAIN` está longe do real e o `last_autoanalyze` é velho: rode `ANALYZE`.
- Não espere do `VACUUM` a devolução de disco: ele não encolhe o arquivo.

### Quando pedir autorização ao desenvolvedor

- Antes de rodar `VACUUM FULL` numa tabela em uso: ele bloqueia até `SELECT` e precisa de espaço para a cópia nova. Com uma transação aberta na tabela, o `VACUUM FULL` ficou esperando e o `SELECT` que chegou depois ficou na fila atrás dele ([`postgresql/07_vacuum_locks.sql`](./postgresql/07_vacuum_locks.sql)). O mesmo vale para `OPTIMIZE TABLE` no MySQL, que recria a tabela, e para `compact` no MongoDB.
- Antes de mudar parâmetro de autovacuum numa tabela fora de um banco de teste: baixar o `scale_factor` ou desligar o autovacuum nela.
- Antes de encerrar a sessão ou a transação que está segurando o vacuum.
- No que este tema não define, vale a regra geral do repositório: o que faltar nas instruções da feature se pergunta ao desenvolvedor.

---

## A ideia central

No PostgreSQL, `UPDATE` e `DELETE` **não apagam a linha na hora**. Por causa do MVCC, a versão antiga fica no heap como linha morta (dead tuple) até que nenhuma transação possa mais enxergá-la. `VACUUM` é a faxina que passa depois: libera o espaço das linhas mortas para reuso, limpa as entradas delas nos índices, atualiza o visibility map e congela linhas antigas para o contador de transações não dar a volta. Quem roda isso no dia a dia é o **autovacuum**; performance de tabela com muita escrita começa por saber se ele está dando conta.

No exemplo, a mesma tabela `grades` do [`explain`](../explain) (`id`, `g` = nota, nome do aluno), índice apenas em `id` e `g`, aqui com 10 milhões de linhas num PostgreSQL 16 local, logo depois de atualizar a nota de 3 milhões de alunos. Todos os números abaixo foram medidos nela.

```sql
SELECT n_live_tup, n_dead_tup, last_autovacuum, last_autoanalyze
FROM pg_stat_user_tables
WHERE relname = 'grades';
--  n_live_tup | n_dead_tup | last_autovacuum | last_autoanalyze
--    10000000 |    3000000 |                 |
```

> Complemento, medido em [`postgresql/04_bulk_update_vacuum.sql`](./postgresql/04_bulk_update_vacuum.sql): os exemplos desta pasta refazem estas medições numa `grades` carregada por eles, em outra máquina; nela a consulta acima mostrou `n_live_tup` em 10000080 e `n_dead_tup` em 3000000. O que eles medem em cada trecho está em [O que os exemplos provam](#o-que-os-exemplos-provam).

NOTA = `n_live_tup` e `n_dead_tup` são estimativas, não contagem física. E nos experimentos o autovacuum da tabela ficou desligado (`ALTER TABLE grades SET (autovacuum_enabled = off)`) para o resultado não depender da hora em que ele passa; por isso `last_autovacuum` vazio. Em produção ele fica ligado.

| Campo              | O que significa                                                                                                             |
| ------------------ | --------------------------------------------------------------------------------------------------------------------------- |
| `n_live_tup`       | Estimativa de linhas vivas.                                                                                                 |
| `n_dead_tup`       | Estimativa de linhas mortas ainda ocupando espaço: versões antigas de `UPDATE` e linhas de `DELETE` à espera do vacuum.     |
| `last_autovacuum`  | Última vez que o autovacuum limpou a tabela (`last_vacuum` é o do comando manual). Vazio = nunca passou.                    |
| `last_autoanalyze` | Última atualização automática das estatísticas, as mesmas que alimentam o `rows` do `EXPLAIN`.                              |

Vigiamos aqui 3 números principais.

### `n_dead_tup`: o lixo e o gatilho

- O autovacuum acorda a cada 1 minuto e limpa a tabela quando `n_dead_tup` passa de **50 + 20% das linhas**. Na tabela de 10M, o gatilho é 2.000.066.
- Medido: com 1 milhão de linhas mortas, 80 s depois ele não tinha passado. Com mais 1,5 milhão (2,5M no total), a limpeza terminou 55 s depois do `UPDATE`.
- 20% é proporcional ao tamanho: na tabela de 200M do explain são 40 milhões de linhas mortas antes de ele se mexer. Em tabela grande o fator se baixa por tabela: `ALTER TABLE grades SET (autovacuum_vacuum_scale_factor = 0.01);`

> Complemento: o PostgreSQL 18 ganhou um teto para esse gatilho, `autovacuum_vacuum_max_threshold` (padrão 100 milhões de linhas). E desde o 13 o autovacuum também dispara por **inserts** (base de 1000 + 20%), para manter visibility map e congelamento em dia em tabela que só recebe insert.

### `last_autovacuum` e `last_autoanalyze`: ele está passando?

- `n_dead_tup` alto com `last_autovacuum` vazio ou antigo: ou o gatilho está alto demais para a tabela, ou algo está segurando o vacuum (Experimento 3).
- O autoanalyze tem gatilho próprio: **50 + 10% das linhas** alteradas (1.000.058 aqui; 1 milhão de updates não disparou).
- Estatística velha é `rows` errado no plano. Medido: 500 mil linhas novas com `g = 500`, sem `ANALYZE`. A estimativa da tabela dizia 10.000.080 com 10.500.000 linhas lá dentro, e o planner estimou 45.593 linhas para `g = 500` onde vieram 500.000. Depois do `ANALYZE`: 523.577. É o complemento do doc de [`explain`](../explain), em números.

### `age(relfrozenxid)`: o prazo que não se negocia

```sql
SELECT relname, age(relfrozenxid) FROM pg_class WHERE relname = 'grades';
```

- O id de transação (XID) tem 32 bits, cerca de 4 bilhões. Linha antiga precisa ser "congelada" pelo vacuum antes de o contador dar a volta; toda tabela precisa de vacuum ao menos uma vez a cada 2 bilhões de transações.
- Aos **200 milhões** (`autovacuum_freeze_max_age`) o autovacuum força a passada na tabela, mesmo que o autovacuum esteja desligado nela.
- Faltando 40 milhões para a volta, o banco começa a avisar. Faltando 3 milhões, para de aceitar comandos que gerem XID novo; só leitura.

## Experimento 1 — UPDATE em massa: o que o VACUUM devolve

```sql
UPDATE grades SET g = g + 1 WHERE id <= 3000000;
VACUUM grades;
UPDATE grades SET g = g + 1 WHERE id > 3000000 AND id <= 6000000;
VACUUM (VERBOSE) grades;
VACUUM FULL grades;
```

| Passo                             | Heap   | Índices | Linhas mortas |
| --------------------------------- | ------ | ------- | ------------- |
| Início                            | 651 MB | 429 MB  | nenhuma       |
| `UPDATE` em 3M de linhas          | 847 MB | 554 MB  | 3 milhões     |
| `VACUUM`                          | 847 MB | 554 MB  | nenhuma       |
| `UPDATE` em outras 3M de linhas   | 847 MB | 733 MB  | 3 milhões     |
| `VACUUM`                          | 847 MB | 733 MB  | nenhuma       |
| `VACUUM FULL` (20,5 s)            | 651 MB | 429 MB  | nenhuma       |

O que o segundo `VACUUM (VERBOSE)` reportou (linhas principais):

```
pages: 0 removed, 108334 remain, 50001 scanned (46.15% of total)
tuples: 3000000 removed, 8384591 remain, 0 are dead but not yet removable
index scan needed: 25000 pages from table (23.08% of total) had 3000000 dead item identifiers removed
```

- **`UPDATE` é versão nova + versão antiga morta.** Atualizar 30% das linhas deixou o heap 30% maior.
- **`VACUUM` não encolhe o arquivo:** `pages: 0 removed`. O espaço vira livre *dentro* da tabela, e o segundo `UPDATE` de 3M coube inteiro nele; o heap parou em 847 MB. (`remain` nessa saída é estimativa.)
- **Índice incha e não desincha:** 429 → 554 → 733 MB. Como `g` é coluna indexada, cada `UPDATE` criou entrada nova em **todos** os índices (o comportamento do doc de [`postgres_indexing`](../../indexing/postgres_indexing)), e espaço livre em página de índice só serve para chaves da mesma faixa.
- **`VACUUM FULL` devolve tudo**, mas reescrevendo tabela e índices com a tabela travada.

|                    | `VACUUM`                                               | `VACUUM FULL`                                     |
| ------------------ | ------------------------------------------------------ | ------------------------------------------------- |
| Linhas mortas      | Remove; o espaço fica reutilizável                     | Remove                                            |
| Tamanho em disco   | Não diminui (só se as últimas páginas ficarem vazias)  | Diminui: tabela e índices são reescritos          |
| Lock               | Convive com `SELECT`, `INSERT`, `UPDATE`, `DELETE`     | `ACCESS EXCLUSIVE`: bloqueia até `SELECT`         |
| Disco extra        | Não precisa                                            | Precisa de espaço para a cópia nova               |

```mermaid
flowchart LR
    U["UPDATE<br/>cria versão nova"] --> D["Versão antiga<br/>vira linha morta"]
    D -->|VACUUM| F["Espaço livre<br/>dentro da tabela"]
    F -->|próximo INSERT ou UPDATE| R["Espaço reusado:<br/>o arquivo não cresce"]
    D -->|VACUUM FULL| C[("Tabela e índices reescritos:<br/>arquivo encolhe, lock exclusivo")]
```

> Complemento: para desinchar sem travar a tabela existem `REINDEX CONCURRENTLY` (só índices) e a extensão `pg_repack` (tabela).

## Experimento 2 — index-only scan e o visibility map

```sql
EXPLAIN (ANALYZE, BUFFERS) SELECT id FROM grades WHERE id BETWEEN 1 AND 100000;
```

O plano é `Index Only Scan` nos três momentos. O que muda:

| Momento                          | `Heap Fetches` | Páginas tocadas | Execution Time |
| -------------------------------- | -------------- | --------------- | -------------- |
| Tabela com vacuum em dia         | 0              | 277             | 8,6 ms         |
| Depois do `UPDATE`, sem vacuum   | 200.000        | 400.549         | 89,2 ms        |
| Depois do `VACUUM`               | 0              | 550             | 8,8 ms         |

- O visibility map marca as páginas em que todas as linhas são visíveis para todo mundo. O index-only scan consulta esse mapa; página marcada, ele nem visita o heap.
- Depois do `UPDATE` as páginas perdem a marca, e o índice passa a ter duas entradas por linha (versão antiga e nova): 200.000 idas ao heap para devolver 100.000 ids, 10 vezes mais lento.
- **Só o vacuum remarca o mapa.** "Index Only Scan" no plano com `Heap Fetches` alto é sinal de vacuum atrasado, não de índice ruim. Limpeza pequena não remarca: com linhas mortas em menos de 2% das páginas o `VACUUM` pula os índices (`index scan bypassed`), e depois dele a consulta ainda fez 100.000 `Heap Fetches`, zerados com `VACUUM (INDEX_CLEANUP ON)` ([`postgresql/05_index_only_visibility_map.sql`](./postgresql/05_index_only_visibility_map.sql)).
- As 550 páginas no final, contra 277 no início, são o índice inchado do Experimento 1.

## Experimento 3 — transação aberta segura o vacuum

```sql
-- sessão A: abre e fica parada
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT count(*) FROM grades WHERE id < 10;

-- sessão B
UPDATE grades SET g = g + 1 WHERE id <= 1000000;
VACUUM (VERBOSE) grades;
-- tuples: 0 removed, 11000000 remain, 1000000 are dead but not yet removable

-- sessão A dá COMMIT; sessão B repete
VACUUM (VERBOSE) grades;
-- tuples: 1000000 removed, 9181799 remain, 0 are dead but not yet removable
```

- O vacuum só remove o que **nenhuma transação aberta ainda pode enxergar**. A sessão A começou antes do `UPDATE`, então para ela as versões antigas ainda valem (é o [`REPEATABLE READ`](../../race_conditions/repeatable_read) dos docs de concurrency), e o vacuum passa sem levar nada.
- Uma única transação esquecida trava a limpeza do banco. Os suspeitos: sessão `idle in transaction`, slot de replicação abandonado e prepared transaction que ninguém fechou.
- Para achar quem está segurando:

```sql
SELECT pid, state, age(backend_xmin) AS xmin_age, now() - xact_start AS aberta_ha
FROM pg_stat_activity
WHERE backend_xmin IS NOT NULL
ORDER BY age(backend_xmin) DESC;
```

## Como ler a saúde do vacuum

```mermaid
flowchart TD
    A["Consulte pg_stat_user_tables"] --> B{"n_dead_tup alto<br/>perto de n_live_tup?"}
    B -->|Não| OK["Vacuum em dia"]
    B -->|Sim| C{"last_autovacuum<br/>recente?"}
    C -->|Vazio ou antigo| D["Gatilho alto para a tabela:<br/>baixar scale_factor nela"]
    C -->|Recente, e o lixo continua| E["Algo segura o vacuum:<br/>transação longa, slot, prepared"]
    A --> F["Index Only Scan com Heap Fetches alto?<br/>Visibility map atrasado"]
    A --> G["rows do EXPLAIN longe do real?<br/>last_autoanalyze velho: rode ANALYZE"]
    A --> H["Tabela inchada depois de limpeza grande?<br/>VACUUM não devolve disco, VACUUM FULL trava"]
    A --> I["age de relfrozenxid perto de 200M?<br/>Vem vacuum forçado contra wraparound"]
```

## Conclusão

Vacuum é o preço do MVCC: toda escrita deixa lixo, e é ele que recolhe. Antes de culpar "o banco inchado" ou "o índice que não funciona", vale olhar se a faxina está passando e se alguém está segurando a porta.

---

## O que os exemplos provam

Complemento ao texto acima. Os exemplos do PostgreSQL refazem cada medição numa `grades` de 10 milhões de linhas carregada por eles, em outra máquina. Os de MySQL e MongoDB medem o que ocupa o lugar do vacuum nesses bancos. Tamanhos e contagens são os desta carga; tempos são mediana de 3 execuções.

O que os exemplos desta pasta medem no PostgreSQL 16, trecho a trecho:

| Trecho do texto | Medido nos exemplos | Exemplo |
| --- | --- | --- |
| Gatilho do autovacuum | 1 milhão de linhas mortas: nada em 80 s. 2,5 milhões: limpeza 36 s depois do `UPDATE` (29, 36 e 37 s em três execuções; depende de onde o ciclo de 1 minuto está) | `01` |
| Fator por tabela | Duas tabelas iguais de 100 mil linhas, com 5.000 mortas cada: a do fator em 1% (gatilho de 1.050) foi limpa no ciclo seguinte; a do padrão de 20% (gatilho de 20.050), não | `01` |
| Gatilho por inserts | Tabela de 100 mil linhas que recebeu 30 mil inserts (gatilho de 21.000): limpa pelo autovacuum com `n_dead_tup` em zero | `01` |
| Estatística velha | Estimativa da tabela em 10.023.098 com 10.500.000 linhas lá dentro; 20.714 linhas estimadas para `g = 500` onde vieram 500.000; depois do `ANALYZE`, 485.095 | `02` |
| `age(relfrozenxid)` | `autovacuum_freeze_max_age` lido do servidor: 200000000. Em escala reduzida: tabela com `autovacuum_enabled = off` e limite de 100 mil (o mínimo aceito; 99.999 dá o erro `22023`), limpa pelo autovacuum depois de 100.100 transações, com `age(relfrozenxid)` caindo de 100.103 para 2 | `03` |
| Experimento 1 | Heap: 651 → 846 MB, e 846 MB até o `VACUUM FULL`. Índices: 429 → 554 → 732 MB. `VACUUM (VERBOSE)`: `50002 scanned (46.16% of total)`, `8384619 remain`, `25001 pages`. `REINDEX TABLE CONCURRENTLY`: índices de volta a 429 MB em 13,2 s, heap igual. `VACUUM FULL`: heap de volta a 651 MB em 11,3 s; logo depois dele nenhuma das 83.334 páginas estava marcada no visibility map (`relallvisible = 0`), e um `VACUUM` comum marcou todas | `04` |
| Experimento 2 | `Heap Fetches`, páginas e tempo nos três momentos: 0, 277 e 10,0 ms; 200.000, 400.549 e 96,1 ms; 0, 550 e 9,3 ms. Limpeza pequena: depois de um `UPDATE` em 100 mil linhas (0,91% das páginas) e de um `VACUUM`, ainda 100.000 `Heap Fetches`; `VACUUM (INDEX_CLEANUP ON) grades` zerou | `05` |
| Experimento 3 | Com a sessão A aberta: `0 removed, 10181751 remain, 1000000 are dead but not yet removable`. Depois do `COMMIT`: `1000000 removed, 8512354 remain`. A consulta em `pg_stat_activity` devolveu a sessão A, `idle in transaction` | `06` |
| Lock | Com uma transação aberta que tinha feito `UPDATE` na tabela, `VACUUM` passou, `VACUUM FULL` ficou esperando e um `SELECT` que chegou depois ficou na fila atrás dele | `07` |
| Teto do gatilho no PostgreSQL 18 | No 16 o parâmetro não existe; no 18.7 vale 100000000. Tabela de 100 mil linhas com o teto em 1.000: limpa com 2.000 linhas mortas; a tabela igual sem teto, não | `08` |

O mesmo roteiro de escrita em massa nos três bancos. No MySQL e no MongoDB ele roda numa cópia de 1 milhão de linhas da `grades` (`grades_churn`):

| | PostgreSQL 16 | MySQL 8.4 (InnoDB) | MongoDB 8 (WiredTiger) |
| --- | --- | --- | --- |
| Quem recolhe as versões antigas | `VACUUM`, disparado pelo autovacuum por tabela | O purge, trabalho contínuo de fundo; não há comando nem gatilho por tabela | O checkpoint, a cada 60 s (`syncdelay`) |
| Onde fica a versão antiga | No próprio heap, como linha morta | No undo log, fora da tabela: a linha é alterada no lugar | Em blocos antigos do arquivo; a versão nova vai para blocos novos |
| `UPDATE` em 30% das linhas | Heap 30% maior: 651 → 846 MB | Coluna sem índice (`name`): arquivo igual, 84 MB. Coluna indexada (`g`): 84 → 96 MB | `storageSize` de 33,8 → 45,9 MB, com 10,4 MB livres dentro |
| Segundo `UPDATE`, em outros 30% | Coube no espaço liberado: heap continua em 846 MB | Arquivo continua em 96 MB | `storageSize` vai a 47,4 MB |
| `DELETE` de metade das linhas | Não medido | Arquivo continua em 96 MB; `DATA_FREE` sobe de 5 para 40 MB | `storageSize` sobe para 61,9 MB, com 20,0 MB livres |
| O que devolve espaço ao sistema operacional | `VACUUM FULL`: 846 → 651 MB, com lock exclusivo | `OPTIMIZE TABLE`, que recria a tabela: 96 → 68 MB em 3,1 s | `compact`, que no primário de um replica set só roda com `force: true`: devolveu 35,3 MB |
| O que uma transação aberta segura | O vacuum: `1000000 are dead but not yet removable` | O purge: history list length de 21 para 3.001, e 69 depois do `COMMIT` e de novas escritas | A versão antiga, até o servidor abortar a transação aos 60 s (`transactionLifetimeLimitSeconds`); a operação seguinte dela recebe `NoSuchTransaction` (251) |
| Onde olhar | `pg_stat_user_tables`, `pg_stat_activity` | `INNODB_TRX`, `INNODB_METRICS` (`trx_rseg_history_len`), `DATA_FREE` | `$collStats`: `storageSize`, `freeStorageSize` |

| Exemplo | O que prova | PostgreSQL | MySQL | MongoDB |
| --- | --- | --- | --- | --- |
| Carga | A mesma `grades` do explain | [`00_setup.sql`](./postgresql/00_setup.sql) | [`00_setup.sql`](./mysql/00_setup.sql) | [`00_setup.js`](./mongodb/00_setup.js) |
| Gatilho do autovacuum | 1 milhão de linhas mortas não dispara, 2,5 milhões disparam; gatilho por inserts; fator por tabela | [`01_autovacuum_trigger.sql`](./postgresql/01_autovacuum_trigger.sql) | | |
| Estatística velha | 500 mil linhas novas sem `ANALYZE`: `rows` errado no plano | [`02_stale_statistics.sql`](./postgresql/02_stale_statistics.sql) | | |
| `age(relfrozenxid)` | Vacuum forçado mesmo com autovacuum desligado na tabela | [`03_freeze_age.sql`](./postgresql/03_freeze_age.sql) | | |
| Experimento 1: escrita em massa | O que cresce, o que é reusado e o que devolve espaço | [`04_bulk_update_vacuum.sql`](./postgresql/04_bulk_update_vacuum.sql) | [`01_bulk_write_purge_optimize.sql`](./mysql/01_bulk_write_purge_optimize.sql) | [`01_bulk_write_reuse_compact.js`](./mongodb/01_bulk_write_reuse_compact.js) |
| Experimento 2: visibility map | `Heap Fetches` sobe depois do `UPDATE` e só o vacuum zera | [`05_index_only_visibility_map.sql`](./postgresql/05_index_only_visibility_map.sql) | | |
| Experimento 3: transação aberta | O que ela segura, e como achar quem é | [`06_open_transaction_holds_vacuum.sql`](./postgresql/06_open_transaction_holds_vacuum.sql) | [`02_open_transaction_holds_purge.sql`](./mysql/02_open_transaction_holds_purge.sql) | [`02_transaction_lifetime_limit.js`](./mongodb/02_transaction_lifetime_limit.js) |
| Locks | `VACUUM` convive com escrita; `VACUUM FULL` bloqueia até `SELECT` | [`07_vacuum_locks.sql`](./postgresql/07_vacuum_locks.sql) | | |
| PostgreSQL 18 | `autovacuum_vacuum_max_threshold`, o teto do gatilho | [`08_pg18_vacuum_max_threshold.sql`](./postgresql/08_pg18_vacuum_max_threshold.sql) | | |
| Restauração | Devolve a `grades` ao estado da carga | [`09_restore.sql`](./postgresql/09_restore.sql) | | |

```bash
tools/run src/performance/vacuum/postgresql/00_setup.sql
tools/run src/performance/vacuum/postgresql/04_bulk_update_vacuum.sql
tools/run src/performance/vacuum/postgresql/09_restore.sql     # devolve a tabela ao estado da carga
tools/verify src/performance/vacuum                            # todos, na ordem, com conferência
```

O `00_setup` desta pasta chama a carga do tema [`explain`](../explain). No PostgreSQL, os exemplos `01` a `06` alteram a `grades` (notas, linhas mortas, espaço livre) e foram medidos nessa ordem; o `09` a devolve ao estado da carga. Vários esperam o autovacuum de verdade ou reescrevem a tabela: a pasta do PostgreSQL leva em torno de 7 minutos. O `08` roda no serviço `postgres18`, em tabelas próprias.

## Verificado em

PostgreSQL 16.15, PostgreSQL 18.7 (exemplo `08`), MySQL 8.4.13 (InnoDB) e MongoDB 8.3.18, em 2026-12-30. Os 16 exemplos da pasta passam em `tools/verify src/performance/vacuum`. Tamanhos, contagens de linhas e planos são os desta carga; tempos são mediana de 3 execuções e variam de máquina para máquina, e o instante em que o autovacuum passa depende de onde o ciclo de 1 minuto dele está. As saídas e os números do corpo do texto são os da medição original, num PostgreSQL 16 local.

Não verificado: o aviso faltando 40 milhões de transações para a volta e o modo só leitura faltando 3 milhões (exigiriam consumir 2 bilhões de transações); `pg_repack` (a imagem `postgres:16-alpine` não traz a extensão); slot de replicação abandonado e prepared transaction segurando o vacuum (dos três suspeitos, o reproduzido é a sessão `idle in transaction`).
