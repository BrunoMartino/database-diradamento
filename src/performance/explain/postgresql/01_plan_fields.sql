-- EXPLAIN · PostgreSQL · 01: os campos de um nó do plano
--
-- EXPLAIN devolve o plano sem executar a query. Cada nó traz o tipo de
-- acesso, o custo (startup..total), a estimativa de linhas e a largura
-- média da linha. Aqui: de onde sai cada número do Seq Scan, por que o
-- custo não é tempo, e por que LIMIT 1 volta na hora em 10 milhões de linhas.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain/postgresql/01_plan_fields.sql

EXPLAIN SELECT * FROM grades;

SELECT perf_check(p ->> 'Node Type' = 'Seq Scan' AND (p ->> 'Startup Cost')::numeric = 0
                  AND (p ->> 'Plan Width')::int = 31,
                  'sem filtro e pedindo tudo: Seq Scan, startup 0, width 31')
FROM (SELECT perf_plan('SELECT * FROM grades') -> 'Plan' AS p) AS plan;

-- Custo é uma unidade arbitrária de trabalho, não milissegundos. O total do
-- Seq Scan é páginas × seq_page_cost + linhas × cpu_tuple_cost.
SELECT relpages                                 AS pages,
       reltuples::bigint                        AS estimated_rows,
       current_setting('seq_page_cost')         AS seq_page_cost,
       current_setting('cpu_tuple_cost')        AS cpu_tuple_cost,
       relpages * current_setting('seq_page_cost')::numeric
           + reltuples::bigint * current_setting('cpu_tuple_cost')::numeric AS total_cost
FROM pg_class WHERE relname = 'grades';

SELECT perf_check((perf_plan('SELECT * FROM grades') -> 'Plan' ->> 'Total Cost')::numeric
                      = relpages * current_setting('seq_page_cost')::numeric
                        + reltuples::bigint * current_setting('cpu_tuple_cost')::numeric,
                  'custo total = páginas × seq_page_cost + linhas × cpu_tuple_cost')
FROM pg_class WHERE relname = 'grades';

-- rows também é estimativa: vem de reltuples, que o ANALYZE calcula por amostra.
SELECT perf_check(abs(reltuples - 10000000) BETWEEN 1 AND 1000,
                  'rows estimado (' || reltuples::bigint || ') fica a menos de 1000 das 10.000.000 linhas reais, sem ser igual')
FROM pg_class WHERE relname = 'grades';

-- Startup 0 quer dizer que a primeira linha sai sem trabalho prévio: com
-- LIMIT 1 o plano para na primeira linha e o custo total despenca.
EXPLAIN SELECT * FROM grades LIMIT 1;

SELECT perf_check((perf_plan('SELECT * FROM grades LIMIT 1') -> 'Plan' ->> 'Total Cost')::numeric < 1,
                  'LIMIT 1 sobre Seq Scan: custo total menor que 1');

-- Quando o plano precisa trabalhar antes de entregar (aqui, contar tudo),
-- o startup sobe até quase o total: nada sai antes de o trabalho terminar.
SET jit = off;  -- só para as linhas de JIT não entrarem no plano; custo e linhas não mudam
EXPLAIN SELECT count(*) FROM grades;

SELECT perf_check((p ->> 'Startup Cost')::numeric > 100000
                  AND (p ->> 'Total Cost')::numeric - (p ->> 'Startup Cost')::numeric < 1,
                  'agregação: startup alto, quase igual ao total')
FROM (SELECT perf_plan('SELECT count(*) FROM grades') -> 'Plan' AS p) AS plan;
