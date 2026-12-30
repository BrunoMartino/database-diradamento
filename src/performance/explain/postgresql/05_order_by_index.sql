-- EXPLAIN · PostgreSQL · 05: ORDER BY com e sem índice (Experimento 1)
--
-- g tem índice, name não. Ordenar por g usa o índice, que já está em ordem:
-- o startup é quase zero. Ordenar por name obriga a varrer a tabela, ordenar
-- os 10 milhões de linhas e só então entregar a primeira: o startup do nó
-- de Sort explode. O plano se lê de baixo para cima, do nó mais interno
-- (o que roda primeiro) para o mais externo.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain/postgresql/05_order_by_index.sql

EXPLAIN SELECT * FROM grades ORDER BY g;

SELECT perf_check(p ->> 'Node Type' = 'Index Scan' AND p ->> 'Index Name' = 'grades_g_idx'
                  AND (p ->> 'Startup Cost')::numeric < 1
                  AND NOT jsonb_path_exists(p, '$.** ? (@."Node Type" == "Sort")'),
                  'ORDER BY g: Index Scan no índice de g, sem nó de Sort, startup menor que 1')
FROM (SELECT perf_plan('SELECT * FROM grades ORDER BY g') -> 'Plan' AS p) AS plan;

EXPLAIN SELECT * FROM grades ORDER BY name;

SELECT perf_check(p ->> 'Node Type' = 'Gather Merge'
                  AND p -> 'Plans' -> 0 ->> 'Node Type' = 'Sort'
                  AND p -> 'Plans' -> 0 -> 'Plans' -> 0 ->> 'Node Type' = 'Seq Scan'
                  AND (p -> 'Plans' -> 0 -> 'Plans' -> 0 ->> 'Parallel Aware')::boolean
                  AND (p -> 'Plans' -> 0 ->> 'Startup Cost')::numeric > 100000,
                  'ORDER BY name: Parallel Seq Scan, depois Sort (startup acima de 100 mil), depois Gather Merge')
FROM (SELECT perf_plan('SELECT * FROM grades ORDER BY name') -> 'Plan' AS p) AS plan;

-- O startup decide quanto custa a primeira página. Com LIMIT 10 o índice
-- entrega as 10 primeiras quase de graça; sem índice, o LIMIT não evita a
-- leitura da tabela inteira antes da primeira linha.
EXPLAIN SELECT * FROM grades ORDER BY g LIMIT 10;
EXPLAIN SELECT * FROM grades ORDER BY name LIMIT 10;

SELECT perf_check(with_index < 10 AND without_index > 100000,
                  'LIMIT 10: custo total ' || with_index || ' com índice, ' || without_index || ' sem índice')
FROM (SELECT (perf_plan('SELECT * FROM grades ORDER BY g LIMIT 10')    -> 'Plan' ->> 'Total Cost')::numeric AS with_index,
             (perf_plan('SELECT * FROM grades ORDER BY name LIMIT 10') -> 'Plan' ->> 'Total Cost')::numeric AS without_index) AS costs;
