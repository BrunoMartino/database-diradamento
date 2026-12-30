-- EXPLAIN ANALYZE · MySQL · 02: a mesma pergunta, estimativa certa e errada (Experimento 1)
--
-- "Notas de 30 a 39" escrito de dois jeitos. No MySQL nenhuma das duas
-- estimativas sai boa. Com a coluna nua o otimizador consulta o índice de g
-- e estima quase o dobro do real. Com a coluna dentro de FLOOR() ele não
-- estima nada: filtered = 100, como se todas as linhas passassem. Nos dois
-- casos o plano escolhido é ler a tabela inteira.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain_analyze/mysql/02_estimate_right_wrong.sql

EXPLAIN ANALYZE SELECT * FROM grades WHERE g >= 30 AND g < 40;
EXPLAIN SELECT * FROM grades WHERE g >= 30 AND g < 40;

EXPLAIN ANALYZE SELECT * FROM grades WHERE FLOOR(g / 10) = 3;
EXPLAIN SELECT * FROM grades WHERE FLOOR(g / 10) = 3;

EXPLAIN FORMAT=JSON INTO @bare SELECT * FROM grades WHERE g >= 30 AND g < 40;
EXPLAIN FORMAT=JSON INTO @wrapped SELECT * FROM grades WHERE FLOOR(g / 10) = 3;
SELECT (SELECT COUNT(*) FROM grades WHERE g >= 30 AND g < 40)             AS actual_rows,
       JSON_VALUE(@bare, '$.query_block.table.rows_produced_per_join')    AS estimated_bare_column,
       JSON_VALUE(@bare, '$.query_block.table.filtered')                  AS filtered_bare_column,
       JSON_VALUE(@wrapped, '$.query_block.table.rows_produced_per_join') AS estimated_inside_function,
       JSON_VALUE(@wrapped, '$.query_block.table.filtered')               AS filtered_inside_function;

SELECT perf_check((SELECT COUNT(*) FROM grades WHERE g >= 30 AND g < 40) = 999710
                  AND (SELECT COUNT(*) FROM grades WHERE FLOOR(g / 10) = 3) = 999710,
                  'as duas queries devolvem as mesmas 999710 linhas') AS checked;
SELECT perf_check(JSON_VALUE(@bare, '$.query_block.table.rows_produced_per_join') BETWEEN 1200000 AND 3000000
                  AND JSON_VALUE(@bare, '$.query_block.table.access_type') = 'ALL',
                  'coluna nua: estimativa entre 1,2 e 3 milhões para 999710 reais; plano: tabela inteira') AS checked;
SELECT perf_check(JSON_VALUE(@wrapped, '$.query_block.table.filtered') = '100.00'
                  AND JSON_VALUE(@wrapped, '$.query_block.table.possible_keys') IS NULL,
                  'coluna na função: filtered 100.00 (nenhuma estimativa) e nenhum índice candidato') AS checked;
