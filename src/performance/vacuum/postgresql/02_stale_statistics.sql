-- VACUUM · PostgreSQL · 02: estatística velha é rows errado no plano
--
-- last_autoanalyze diz quando as estatísticas da tabela foram atualizadas
-- pela última vez. São elas que alimentam o rows do EXPLAIN. Aqui entram
-- 500 mil linhas novas com g = 500, sem ANALYZE: o planner continua
-- planejando para a tabela antiga. Depois do ANALYZE a estimativa acerta.
--
-- Pressupõe 00_setup.sql. Medido depois do exemplo 01, com o espaço livre
-- que ele deixou na tabela.
-- Rodar: tools/run src/performance/vacuum/postgresql/02_stale_statistics.sql

ALTER TABLE grades SET (autovacuum_enabled = off);  -- só no laboratório: o autoanalyze não entra no meio
ANALYZE grades;                                     -- estatísticas em dia antes de começar

INSERT INTO grades (id, g, name)
SELECT i, 500, left(md5(i::text), 18) FROM generate_series(10000001, 10500000) AS i;

-- A tabela inteira: o que o planner acredita e o que está lá.
EXPLAIN SELECT * FROM grades;
SELECT count(*) AS actual_rows FROM grades;

-- A nota 500: estimado ao lado do real.
EXPLAIN ANALYZE SELECT * FROM grades WHERE g = 500;

SELECT perf_check((p ->> 'Actual Rows')::int = 500000 AND (p ->> 'Plan Rows')::int < 100000,
                  'sem ANALYZE: ' || (p ->> 'Plan Rows') || ' linhas estimadas para g = 500, 500000 reais')
FROM (SELECT perf_plan('SELECT * FROM grades WHERE g = 500', 'ANALYZE') -> 'Plan' AS p) AS plan;

ANALYZE grades;

EXPLAIN SELECT * FROM grades;
EXPLAIN ANALYZE SELECT * FROM grades WHERE g = 500;

SELECT perf_check(abs((p ->> 'Plan Rows')::numeric - 500000) / 500000 < 0.10,
                  'depois do ANALYZE: ' || (p ->> 'Plan Rows') || ' linhas estimadas para g = 500, 500000 reais')
FROM (SELECT perf_plan('SELECT * FROM grades WHERE g = 500', 'ANALYZE') -> 'Plan' AS p) AS plan;

-- Limpeza: as 500 mil linhas saem, para os próximos exemplos partirem de 10 milhões.
DELETE FROM grades WHERE id > 10000000;
VACUUM (ANALYZE) grades;
SELECT perf_check((SELECT count(*) FROM grades) = 10000000, 'a tabela voltou a ter 10000000 linhas');
