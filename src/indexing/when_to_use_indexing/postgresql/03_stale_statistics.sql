-- Quando usar índice · PostgreSQL · 03: estatística velha derruba o plano
--
-- O planner decide com as estatísticas que o ANALYZE guardou. A tabela nasce
-- com 3 linhas (todas 'pending'), recebe ANALYZE e depois uma carga de
-- 3.000.000 de linhas sem atualizar a estatística. Para o planner, 'pending'
-- continua sendo 100% da tabela, e a busca das 33 linhas pendentes vira seq scan
-- na tabela inteira. Depois do ANALYZE, a mesma busca usa o índice.
--
-- autovacuum_enabled = off nesta tabela impede o auto-analyze de consertar a
-- estatística no meio do exemplo (ver 04_autoanalyze.sql).
--
-- Rodar: tools/run src/indexing/when_to_use_indexing/postgresql/03_stale_statistics.sql

\ir _helpers.sql

DROP TABLE IF EXISTS wi_stale;
CREATE TABLE wi_stale (
    id      int  PRIMARY KEY,
    status  text NOT NULL,
    payload text NOT NULL
) WITH (autovacuum_enabled = off);
CREATE INDEX wi_stale_status_idx ON wi_stale (status);

\echo '== 1. três linhas e ANALYZE: a estatística descreve uma tabela de 3 linhas, todas pending =='
INSERT INTO wi_stale VALUES (1, 'pending', 'x'), (2, 'pending', 'x'), (3, 'pending', 'x');
ANALYZE wi_stale;
\pset tuples_only off
SELECT c.reltuples::bigint AS rows_in_stats, c.relpages AS pages_in_stats, s.most_common_vals, s.most_common_freqs
FROM pg_class c JOIN pg_stats s ON s.tablename = c.relname AND s.attname = 'status'
WHERE c.relname = 'wi_stale';
\pset tuples_only on

\echo '== 2. carga de 3.000.000 de linhas, sem ANALYZE: 30 pending, o resto done =='
INSERT INTO wi_stale
SELECT g, CASE WHEN g % 100000 = 0 THEN 'pending' ELSE 'done' END, repeat('x', 60)
FROM generate_series(4, 3000000) g;
\pset tuples_only off
SELECT c.reltuples::bigint AS rows_in_stats, c.relpages AS pages_in_stats,
       pg_relation_size('wi_stale') / 8192 AS real_pages, s.most_common_vals, s.most_common_freqs
FROM pg_class c JOIN pg_stats s ON s.tablename = c.relname AND s.attname = 'status'
WHERE c.relname = 'wi_stale';
\pset tuples_only on

\echo '== 3. o tombo: buscar as 33 linhas pending varre a tabela inteira =='
EXPLAIN (ANALYZE, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM wi_stale WHERE status = 'pending';
SELECT wi_check(wi_plan($$SELECT * FROM wi_stale WHERE status = 'pending'$$) ~ '^Seq Scan on wi_stale',
                'estatística velha: seq scan para devolver 33 linhas de 3.000.000');
SELECT wi_estimate($$SELECT * FROM wi_stale WHERE status = 'pending'$$) AS stale_estimate \gset
SELECT wi_pages($$SELECT * FROM wi_stale WHERE status = 'pending'$$)    AS stale_pages    \gset
\echo '   estimativa do planner:' :stale_estimate 'linhas (real: 33) | páginas lidas:' :stale_pages
SELECT wi_check(:stale_estimate > 1000 * 33, 'o sintoma no plano: estimativa de linhas milhares de vezes acima do real');

\echo '== 4. o erro no outro sentido: done é 99,99% da tabela, e o planner acha que é 1 linha =='
EXPLAIN (ANALYZE, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM wi_stale WHERE status = 'done';
SELECT wi_check(wi_plan($$SELECT * FROM wi_stale WHERE status = 'done'$$) ~ '^Index Scan using wi_stale_status_idx',
                'estatística velha: index scan para devolver quase 3.000.000 de linhas');

\echo '== 5. o remédio: ANALYZE depois da carga =='
ANALYZE wi_stale;
\pset tuples_only off
SELECT c.reltuples::bigint AS rows_in_stats, c.relpages AS pages_in_stats, s.most_common_vals, s.most_common_freqs
FROM pg_class c JOIN pg_stats s ON s.tablename = c.relname AND s.attname = 'status'
WHERE c.relname = 'wi_stale';
\pset tuples_only on
EXPLAIN (ANALYZE, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM wi_stale WHERE status = 'pending';
SELECT wi_check(wi_plan($$SELECT * FROM wi_stale WHERE status = 'pending'$$) ~ '^Index Scan using wi_stale_status_idx',
                'estatística atualizada: a busca das linhas pending usa o índice');
SELECT wi_pages($$SELECT * FROM wi_stale WHERE status = 'pending'$$) AS fresh_pages \gset
\echo '   páginas lidas: antes do ANALYZE' :stale_pages '| depois' :fresh_pages
SELECT wi_check(:stale_pages > 100 * :fresh_pages, 'a mesma consulta lê mais de 100 vezes menos páginas');
SELECT wi_check(wi_plan($$SELECT * FROM wi_stale WHERE status = 'done'$$) ~ '^Seq Scan on wi_stale',
                'e a busca por done, que é a tabela quase inteira, volta a ser seq scan');
