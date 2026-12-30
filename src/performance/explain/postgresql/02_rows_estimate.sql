-- EXPLAIN · PostgreSQL · 02: rows é estimativa, e serve de atalho
--
-- A estimativa de linhas vem das estatísticas, não de contagem física.
-- Quando o número exato não importa (um contador de curtidas, o total de
-- uma listagem), ela responde em microssegundos o que o COUNT(*) responde
-- lendo a tabela inteira.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain/postgresql/02_rows_estimate.sql

\timing on

-- Contagem exata: lê as 10 milhões de linhas.
SELECT count(*) AS exact_count FROM grades;

-- Estimativa da tabela inteira: uma linha do catálogo. É o mesmo número
-- que aparece em rows no EXPLAIN SELECT * FROM grades.
SELECT reltuples::bigint AS estimated_count FROM pg_class WHERE relname = 'grades';

-- Com filtro, a estimativa é o rows do EXPLAIN da query. FORMAT JSON deixa
-- ler o campo por código, sem interpretar texto.
EXPLAIN SELECT * FROM grades WHERE g >= 90;
SELECT (perf_plan('SELECT * FROM grades WHERE g >= 90') -> 'Plan' ->> 'Plan Rows')::bigint AS estimated_count;
SELECT count(*) AS exact_count FROM grades WHERE g >= 90;

\timing off

SELECT perf_check(abs(reltuples - 10000000) / 10000000 < 0.001,
                  'tabela inteira: a estimativa erra menos de 0,1%')
FROM pg_class WHERE relname = 'grades';

SELECT perf_check(abs(estimated - exact) / exact < 0.10,
                  'com filtro: estimativa ' || estimated || ', real ' || exact || ', erro menor que 10%')
FROM (SELECT (perf_plan('SELECT * FROM grades WHERE g >= 90') -> 'Plan' ->> 'Plan Rows')::numeric AS estimated,
             (SELECT count(*) FROM grades WHERE g >= 90)::numeric AS exact) AS counts;
