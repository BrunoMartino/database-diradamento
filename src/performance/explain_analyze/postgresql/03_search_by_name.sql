-- EXPLAIN ANALYZE · PostgreSQL · 03: busca por nome, sem e com índice (Experimento 2)
--
-- Sem índice em name, 3 processos leem as 10 milhões de linhas e descartam
-- todas menos uma: "Rows Removed by Filter" alto ao lado de poucas linhas
-- devolvidas é a assinatura de índice faltando. Com índice, o filtro vira
-- Index Cond e nada é descartado.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain_analyze/postgresql/03_search_by_name.sql

EXPLAIN ANALYZE SELECT * FROM grades WHERE name = 'd1524adbbd8eed2bf4';

SELECT perf_check((p ->> 'Actual Rows')::int = 1
                  AND (scan ->> 'Actual Loops')::int = 3
                  AND (scan ->> 'Actual Rows')::int = 0
                  AND (scan ->> 'Rows Removed by Filter')::bigint = 3333333,
                  'sem índice: 3 processos, 3333333 linhas descartadas em cada um; rows=0 no scan (média por loop), rows=1 no Gather')
FROM (SELECT p, jsonb_path_query_first(p, '$.** ? (@."Node Type" == "Seq Scan")') AS scan
      FROM (SELECT perf_plan($$SELECT * FROM grades WHERE name = 'd1524adbbd8eed2bf4'$$, 'ANALYZE') -> 'Plan' AS p) AS run) AS plan;

-- O índice existe só dentro desta transação: o ROLLBACK o desfaz.
\timing on
BEGIN;
CREATE INDEX grades_name_idx ON grades (name);
\timing off

EXPLAIN ANALYZE SELECT * FROM grades WHERE name = 'd1524adbbd8eed2bf4';

SELECT perf_check(p ->> 'Node Type' = 'Index Scan' AND p ->> 'Index Name' = 'grades_name_idx'
                  AND p ->> 'Index Cond' IS NOT NULL AND p ->> 'Rows Removed by Filter' IS NULL
                  AND (p ->> 'Actual Rows')::int = 1,
                  'com índice: Index Scan, o filtro virou Index Cond e nenhuma linha foi descartada')
FROM (SELECT perf_plan($$SELECT * FROM grades WHERE name = 'd1524adbbd8eed2bf4'$$, 'ANALYZE') -> 'Plan' AS p) AS plan;

SELECT pg_size_pretty(pg_relation_size('grades_name_idx')) AS name_index_size;
ROLLBACK;

SELECT perf_check(to_regclass('grades_name_idx') IS NULL, 'o ROLLBACK desfez o índice de teste');
