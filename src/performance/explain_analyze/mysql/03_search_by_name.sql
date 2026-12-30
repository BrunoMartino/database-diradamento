-- EXPLAIN ANALYZE · MySQL · 03: busca por nome, sem e com índice (Experimento 2)
--
-- Sem índice em name, a varredura lê as 10 milhões de linhas e o Filter
-- devolve uma. O MySQL não imprime "Rows Removed by Filter": a conta é a
-- diferença entre o rows do Table scan (10e+6) e o rows do Filter (1). Com
-- índice, a operação vira "Index lookup" e lê uma linha.
--
-- CREATE INDEX no MySQL não é transacional: o índice de teste é criado e
-- apagado no fim. A construção leva algumas dezenas de segundos.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain_analyze/mysql/03_search_by_name.sql

FLUSH STATUS;
EXPLAIN ANALYZE SELECT * FROM grades WHERE name = 'd1524adbbd8eed2bf4';
SELECT perf_check((SELECT variable_value FROM performance_schema.session_status
                   WHERE variable_name = 'Handler_read_rnd_next') BETWEEN 10000000 AND 10000001,
                  'sem índice: 10 milhões de linhas lidas para devolver 1') AS checked;

SET @started = NOW(6);
CREATE INDEX grades_name_idx ON grades (name);
SELECT ROUND(TIMESTAMPDIFF(MICROSECOND, @started, NOW(6)) / 1e6, 1) AS index_build_seconds;

FLUSH STATUS;
EXPLAIN ANALYZE SELECT * FROM grades WHERE name = 'd1524adbbd8eed2bf4';
SELECT perf_check((SELECT variable_value FROM performance_schema.session_status
                   WHERE variable_name = 'Handler_read_rnd_next') = 0
                  AND (SELECT variable_value FROM performance_schema.session_status
                       WHERE variable_name = 'Handler_read_key') = 1,
                  'com índice: nenhuma linha lida em varredura, 1 busca por chave') AS checked;

DROP INDEX grades_name_idx ON grades;
