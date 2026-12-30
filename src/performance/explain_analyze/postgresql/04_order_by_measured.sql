-- EXPLAIN ANALYZE · PostgreSQL · 04: ORDER BY, agora medido (Experimento 3)
--
-- É o Experimento 1 do explain com o tempo real no lugar do custo. O
-- ANALYZE mostra o que o EXPLAIN não tem como saber: Sort Method. "external
-- merge  Disk" diz que a ordenação não coube no work_mem e foi para arquivo
-- temporário; "top-N heapsort" diz que o LIMIT permitiu guardar só os N
-- melhores em memória.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain_analyze/postgresql/04_order_by_measured.sql

SHOW work_mem;

-- Ordena as 10 milhões de linhas: vai para disco.
EXPLAIN ANALYZE SELECT * FROM grades ORDER BY name;

-- LIMIT 10: ainda lê tudo, mas guarda só os 10 melhores.
EXPLAIN ANALYZE SELECT * FROM grades ORDER BY name LIMIT 10;

SELECT perf_check(sort ->> 'Sort Method' = 'top-N heapsort' AND sort ->> 'Sort Space Type' = 'Memory'
                  AND (scan ->> 'Actual Rows')::bigint * (scan ->> 'Actual Loops')::int BETWEEN 9999998 AND 10000002,
                  'ORDER BY name LIMIT 10: top-N heapsort em ' || (sort ->> 'Sort Space Used') || 'kB de memória, ainda lendo os 10 milhões')
FROM (SELECT jsonb_path_query_first(p, '$.** ? (@."Node Type" == "Sort")')     AS sort,
             jsonb_path_query_first(p, '$.** ? (@."Node Type" == "Seq Scan")') AS scan
      FROM (SELECT perf_plan('SELECT * FROM grades ORDER BY name LIMIT 10', 'ANALYZE') AS p) AS run) AS plan;

-- Com índice não existe nó de Sort: a ordem já vem pronta.
EXPLAIN ANALYZE SELECT * FROM grades ORDER BY g LIMIT 10;

SELECT perf_check(NOT jsonb_path_exists(p, '$.** ? (@."Node Type" == "Sort")')
                  AND jsonb_path_exists(p, '$.** ? (@."Node Type" == "Index Scan" && @."Actual Rows" == 10)'),
                  'ORDER BY g LIMIT 10: Index Scan devolve 10 linhas, sem Sort')
FROM (SELECT perf_plan('SELECT * FROM grades ORDER BY g LIMIT 10', 'ANALYZE') AS p) AS plan;

-- A conferência do sort completo roda a query mais uma vez (em JSON).
SELECT perf_check(sort ->> 'Sort Method' = 'external merge' AND sort ->> 'Sort Space Type' = 'Disk'
                  AND (sort ->> 'Sort Space Used')::bigint > 100000
                  AND (sort ->> 'Actual Startup Time')::numeric > 0.5 * (sort ->> 'Actual Total Time')::numeric,
                  'ORDER BY name: external merge em disco, ' || (sort ->> 'Sort Space Used') || 'kB no processo líder; '
                  || 'o Sort leva ' || round((sort ->> 'Actual Startup Time')::numeric) || ' ms para soltar a primeira linha')
FROM (SELECT jsonb_path_query_first(perf_plan('SELECT * FROM grades ORDER BY name', 'ANALYZE'),
                                    '$.** ? (@."Node Type" == "Sort")') AS sort) AS plan;
