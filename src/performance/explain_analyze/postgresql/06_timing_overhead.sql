-- EXPLAIN ANALYZE · PostgreSQL · 06: medir custa (TIMING OFF)
--
-- Para preencher "actual time", o EXPLAIN ANALYZE lê o relógio duas vezes
-- por linha em cada nó. Em nó que processa milhões de linhas esse
-- cronômetro pesa. TIMING OFF desliga o tempo por nó e mantém as linhas
-- reais e o tempo total. Conclusão: o tempo do EXPLAIN ANALYZE serve para
-- comparar nós dentro do plano, não como tempo absoluto da query.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain_analyze/postgresql/06_timing_overhead.sql

SET max_parallel_workers_per_gather = 0;  -- um processo só, para os três tempos serem comparáveis
SET jit = off;                            -- sem o tempo de compilação do JIT na conta

\timing on
-- 1. A query pura: o tempo é o "Time" que o psql mostra.
SELECT count(*) FROM grades;
\timing off

-- 2. Com EXPLAIN ANALYZE: Execution Time inclui o cronômetro por nó.
EXPLAIN ANALYZE SELECT count(*) FROM grades;

-- 3. Com TIMING OFF: sem "actual time" nos nós, o Execution Time continua.
EXPLAIN (ANALYZE, TIMING OFF) SELECT count(*) FROM grades;

SELECT perf_check(NOT (p -> 'Plan' ? 'Actual Total Time') AND (p -> 'Plan' ->> 'Actual Rows')::int = 1
                  AND p ? 'Execution Time',
                  'TIMING OFF: sem tempo por nó, com linhas reais e Execution Time')
FROM (SELECT perf_plan('SELECT count(*) FROM grades', 'ANALYZE, TIMING OFF') AS p) AS plan;
