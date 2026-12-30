-- EXPLAIN · PostgreSQL · 06: Seq Scan, Index Scan e Index Only Scan
--
-- Os três acessos que o roteiro "Como ler um EXPLAIN" manda procurar:
--   Seq Scan com filtro   lê tudo para devolver pouco: provável índice faltando
--   Index Scan            acha no índice e salta ao heap para buscar o resto da linha
--   Index Only Scan       tudo o que a query pede está no índice: o heap nem é visitado
-- E a pergunta do roteiro: um Index Scan vira index-only com INCLUDE?
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain/postgresql/06_scan_types.sql

SET jit = off;  -- só para as linhas de JIT não entrarem no plano

-- name não tem índice: a tabela inteira é lida para achar uma linha.
EXPLAIN SELECT * FROM grades WHERE name = 'd1524adbbd8eed2bf4';

SELECT perf_check(jsonb_path_exists(p, '$.** ? (@."Node Type" == "Seq Scan" && @."Filter" != null)'),
                  'filtro por name: Seq Scan com Filter')
FROM (SELECT perf_plan($$SELECT * FROM grades WHERE name = 'd1524adbbd8eed2bf4'$$) -> 'Plan' AS p) AS plan;

-- id tem índice. Pedindo a linha inteira: Index Scan (índice + heap).
EXPLAIN SELECT * FROM grades WHERE id = 10;
-- Pedindo só o id: Index Only Scan (o índice responde sozinho).
EXPLAIN SELECT id FROM grades WHERE id = 10;

SELECT perf_check(perf_plan('SELECT * FROM grades WHERE id = 10')  -> 'Plan' ->> 'Node Type' = 'Index Scan'
              AND perf_plan('SELECT id FROM grades WHERE id = 10') -> 'Plan' ->> 'Node Type' = 'Index Only Scan',
                  'id = 10: Index Scan pedindo *, Index Only Scan pedindo só id');

-- INCLUDE leva colunas a mais para dentro do índice. A query pede g e name;
-- o índice de g não tem name, então o plano precisa do heap.
EXPLAIN SELECT g, name FROM grades WHERE g = 50;

-- CREATE INDEX é transacional no PostgreSQL: o índice existe só dentro
-- desta transação e o ROLLBACK o desfaz, sem deixar nada na tabela.
\timing on
BEGIN;
CREATE INDEX grades_g_name_idx ON grades (g) INCLUDE (name);
\timing off
EXPLAIN SELECT g, name FROM grades WHERE g = 50;

SELECT perf_check(p ->> 'Node Type' = 'Index Only Scan' AND p ->> 'Index Name' = 'grades_g_name_idx',
                  'com INCLUDE (name), a mesma query vira Index Only Scan')
FROM (SELECT perf_plan('SELECT g, name FROM grades WHERE g = 50') -> 'Plan' AS p) AS plan;
ROLLBACK;

SELECT perf_check(to_regclass('grades_g_name_idx') IS NULL, 'o ROLLBACK desfez o índice de teste');
