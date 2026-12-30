-- EXPLAIN ANALYZE · PostgreSQL 18 · 08: BUFFERS automático e linhas com duas casas
--
-- Duas mudanças do PostgreSQL 18 na saída do EXPLAIN ANALYZE:
--   1. BUFFERS vem ligado junto com ANALYZE (desliga-se com BUFFERS OFF);
--   2. as linhas reais aparecem com duas casas decimais. Como rows é média
--      por loop, 1 linha em 3 processos aparece como rows=0.33, e não mais
--      como o rows=0 que engana no PostgreSQL 16 (exemplo 03).
--
-- Roda no serviço postgres18, numa tabela própria de 1 milhão de linhas com
-- a mesma fórmula da grades.
--
-- Rodar: tools/run src/performance/explain_analyze/postgresql/08_pg18_buffers_and_rows.sql
-- servico: postgres18

\ir ../../explain/postgresql/_helpers.sql

SELECT perf_check(current_setting('server_version_num')::int >= 180000,
                  'rodando no PostgreSQL ' || current_setting('server_version'));

DROP TABLE IF EXISTS grades_pg18;
CREATE TABLE grades_pg18 AS
SELECT i AS id,
       round(('x' || substr(md5(i::text), 25, 8))::bit(32)::bigint / 2^32 * 100) AS g,
       left(md5(i::text), 18) AS name
FROM generate_series(1, 1000000) AS i;
ALTER TABLE grades_pg18 ADD PRIMARY KEY (id);
VACUUM (ANALYZE) grades_pg18;

-- 1. Sem pedir BUFFERS, a linha "Buffers" aparece. E rows=10.00.
EXPLAIN ANALYZE SELECT * FROM grades_pg18 WHERE id <= 10;

SELECT perf_check(p ? 'Shared Hit Blocks' AND p ->> 'Actual Rows' = '10.00',
                  'EXPLAIN ANALYZE puro: conta páginas (Buffers) e mostra rows=10.00')
FROM (SELECT perf_plan('SELECT * FROM grades_pg18 WHERE id <= 10', 'ANALYZE') -> 'Plan' AS p) AS plan;

-- BUFFERS OFF devolve a saída curta.
EXPLAIN (ANALYZE, BUFFERS OFF) SELECT * FROM grades_pg18 WHERE id <= 10;

SELECT perf_check(NOT (perf_plan('SELECT * FROM grades_pg18 WHERE id <= 10', 'ANALYZE, BUFFERS OFF') -> 'Plan' ? 'Shared Hit Blocks'),
                  'com BUFFERS OFF a contagem de páginas some');

-- 2. Uma linha achada por 3 processos: rows=0.33 no scan, rows=1.00 no Gather.
EXPLAIN ANALYZE SELECT * FROM grades_pg18 WHERE name = 'c4ca4238a0b923820d';

SELECT perf_check(scan ->> 'Actual Rows' = '0.33' AND (scan ->> 'Actual Loops')::int = 3
                  AND p ->> 'Actual Rows' = '1.00',
                  'Parallel Seq Scan: rows=0.33 com loops=3; Gather: rows=1.00')
FROM (SELECT p, jsonb_path_query_first(p, '$.** ? (@."Node Type" == "Seq Scan")') AS scan
      FROM (SELECT perf_plan($$SELECT * FROM grades_pg18 WHERE name = 'c4ca4238a0b923820d'$$, 'ANALYZE') -> 'Plan' AS p) AS run) AS plan;

DROP TABLE grades_pg18;
