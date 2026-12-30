-- Paginação · PostgreSQL · 01: OFFSET lê e descarta tudo o que pula
--
-- Cada página pede LIMIT 10 e um ponto de início. Com OFFSET o banco não
-- "vai direto" para a linha N: percorre o índice desde o começo, lê N
-- linhas, joga fora e devolve as 10 seguintes. O custo cresce com a
-- profundidade da página.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/pagination/postgresql/01_offset_cost.sql

-- Página 1 e página 90.001: o rows do Index Scan é o que foi lido.
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM posts ORDER BY id LIMIT 10 OFFSET 0;
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM posts ORDER BY id LIMIT 10 OFFSET 900000;

-- A mesma medição em várias profundidades, 3 execuções de cada: linhas
-- lidas pelo Index Scan, páginas de 8 kB tocadas e mediana do tempo.
CREATE TEMP TABLE offset_runs AS
SELECT skipped, attempt,
       perf_plan(format('SELECT * FROM posts ORDER BY id LIMIT 10 OFFSET %s', skipped), 'ANALYZE, BUFFERS') AS run
FROM unnest(ARRAY[0, 10, 1000, 100000, 500000, 900000]) AS skipped, generate_series(1, 3) AS attempt;

SELECT skipped AS "offset",
       max((run -> 'Plan' -> 'Plans' -> 0 ->> 'Actual Rows')::int) AS rows_read,
       max((run -> 'Plan' ->> 'Shared Hit Blocks')::int + (run -> 'Plan' ->> 'Shared Read Blocks')::int) AS pages_touched,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY (run ->> 'Execution Time')::float8)::numeric, 3) AS median_ms
FROM offset_runs
GROUP BY skipped ORDER BY skipped;

SELECT perf_check(bool_and((run -> 'Plan' -> 'Plans' -> 0 ->> 'Actual Rows')::int = skipped + 10),
                  'em toda profundidade, linhas lidas = offset + 10')
FROM offset_runs;
