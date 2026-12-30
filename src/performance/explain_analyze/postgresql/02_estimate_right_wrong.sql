-- EXPLAIN ANALYZE · PostgreSQL · 02: a mesma pergunta, estimativa certa e errada (Experimento 1)
--
-- "Notas de 30 a 39" escrito de dois jeitos. Com a coluna nua, o planner
-- usa as estatísticas de g e acerta de perto. Com a coluna dentro de uma
-- função não existe estatística: ele chuta 0,5% da tabela, erra 20 vezes,
-- e o índice de g fica fora de alcance.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain_analyze/postgresql/02_estimate_right_wrong.sql

EXPLAIN ANALYZE SELECT * FROM grades WHERE g >= 30 AND g < 40;

SELECT perf_check(p ->> 'Node Type' = 'Bitmap Heap Scan'
                  AND (p ->> 'Actual Rows')::bigint = 999710
                  AND abs((p ->> 'Plan Rows')::numeric - 999710) / 999710 < 0.10,
                  'coluna nua: bitmap no índice de g, ' || (p ->> 'Plan Rows') || ' estimadas para 999710 reais (erro menor que 10%)')
FROM (SELECT perf_plan('SELECT * FROM grades WHERE g >= 30 AND g < 40', 'ANALYZE') -> 'Plan' AS p) AS plan;

EXPLAIN ANALYZE SELECT * FROM grades WHERE floor(g / 10) = 3;

SELECT perf_check(scan ->> 'Node Type' = 'Seq Scan'
                  AND (p ->> 'Plan Rows')::bigint BETWEEN 49990 AND 50010
                  AND (p ->> 'Actual Rows')::bigint = 999710
                  AND (scan ->> 'Rows Removed by Filter')::bigint * (scan ->> 'Actual Loops')::int > 8900000,
                  'coluna na função: Seq Scan, ' || (p ->> 'Plan Rows') || ' estimadas (0,5% da tabela) para 999710 reais, 9 milhões descartadas pelo filtro')
FROM (SELECT p, jsonb_path_query_first(p, '$.** ? (@."Node Type" == "Seq Scan")') AS scan
      FROM (SELECT perf_plan('SELECT * FROM grades WHERE floor(g / 10) = 3', 'ANALYZE') -> 'Plan' AS p) AS run) AS plan;

-- Quando não dá para tirar a função da query, dá para ensinar a expressão
-- ao planner: CREATE STATISTICS sobre a expressão, e ANALYZE para colher.
-- (Dentro de uma transação desfeita no fim, para a tabela ficar como estava.)
BEGIN;
CREATE STATISTICS grades_decade_stats ON (floor(g / 10)) FROM grades;
ANALYZE grades;
EXPLAIN SELECT * FROM grades WHERE floor(g / 10) = 3;

SELECT perf_check(abs((perf_plan('SELECT * FROM grades WHERE floor(g / 10) = 3') -> 'Plan' ->> 'Plan Rows')::numeric
                      - 999710) / 999710 < 0.10,
                  'com estatística sobre floor(g / 10), a estimativa volta a ficar a menos de 10% do real');
ROLLBACK;
