-- EXPLAIN ANALYZE · PostgreSQL · 01: o estimado ao lado do real
--
-- EXPLAIN ANALYZE executa a query e devolve o plano do EXPLAIN com o que
-- aconteceu: actual time (ms até a primeira e até a última linha), rows
-- (linhas que o nó devolveu) e loops (quantas vezes o nó rodou). actual
-- time e rows são MÉDIA POR EXECUÇÃO do nó: o total é o valor × loops.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain_analyze/postgresql/01_estimated_vs_actual.sql

EXPLAIN ANALYZE SELECT * FROM grades;

SELECT perf_check((p -> 'Plan' ->> 'Actual Rows')::bigint = 10000000
                  AND (p -> 'Plan' ->> 'Plan Rows')::bigint <> 10000000
                  AND abs((p -> 'Plan' ->> 'Plan Rows')::bigint - 10000000) < 1000
                  AND (p -> 'Plan' ->> 'Actual Loops')::int = 1,
                  'Seq Scan: ' || (p -> 'Plan' ->> 'Plan Rows') || ' linhas estimadas, 10000000 reais, loops=1')
FROM (SELECT perf_plan('SELECT * FROM grades', 'ANALYZE') AS p) AS plan;

-- loops em join: o nó de dentro roda uma vez por linha do nó de fora. O
-- Index Scan abaixo parece instantâneo e de 1 linha; foram 1000 execuções.
EXPLAIN ANALYZE
SELECT * FROM generate_series(1, 1000) AS wanted (id) JOIN grades USING (id);

SELECT perf_check(inner_node ->> 'Node Type' = 'Index Scan'
                  AND (inner_node ->> 'Actual Loops')::int = 1000
                  AND (inner_node ->> 'Actual Rows')::int = 1
                  AND (p -> 'Plan' ->> 'Actual Rows')::int = 1000,
                  'join: Index Scan com rows=1 e loops=1000, 1000 linhas no total')
FROM (SELECT p, jsonb_path_query_first(p, '$.** ? (@."Node Type" == "Index Scan")') AS inner_node
      FROM (SELECT perf_plan('SELECT * FROM generate_series(1, 1000) AS wanted (id) JOIN grades USING (id)',
                             'ANALYZE') AS p) AS run) AS plan;

-- loops em plano paralelo: são os processos (o líder e 2 workers). Cada um
-- leu em média um terço da tabela: rows × loops dá os 10 milhões.
SET jit = off;  -- só para as linhas de JIT não entrarem no plano
EXPLAIN ANALYZE SELECT count(*) FROM grades;

SELECT perf_check((scan ->> 'Actual Loops')::int = 3
                  AND (scan ->> 'Actual Rows')::bigint * (scan ->> 'Actual Loops')::int BETWEEN 9999998 AND 10000002,
                  'Parallel Seq Scan: rows=' || (scan ->> 'Actual Rows') || ' com loops=3, os 10 milhões somando os processos')
FROM (SELECT jsonb_path_query_first(perf_plan('SELECT count(*) FROM grades', 'ANALYZE'),
                                    '$.** ? (@."Node Type" == "Seq Scan")') AS scan) AS plan;
