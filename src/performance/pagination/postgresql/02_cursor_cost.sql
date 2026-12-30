-- Paginação · PostgreSQL · 02: cursor lê só a página
--
-- No lugar de contar linhas puladas, a query diz onde a página anterior
-- parou: WHERE id > <último id visto>. O índice desce direto nesse ponto
-- e lê 10 linhas, em qualquer profundidade. O id é o "cursor".
-- O que se perde: não existe "ir para a página N", só próxima e anterior.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/pagination/postgresql/02_cursor_cost.sql

-- Primeira página: sem cursor ainda. O último id devolvido é 10.
SELECT id, title FROM posts ORDER BY id LIMIT 10;

-- Próxima: começa logo depois do último id visto.
SELECT id, title FROM posts WHERE id > 10 ORDER BY id LIMIT 10;

-- Anterior (estando na página 11 a 20): as 10 antes do primeiro id visto,
-- lidas de trás para frente e reordenadas.
SELECT id, title FROM (SELECT id, title FROM posts WHERE id < 11 ORDER BY id DESC LIMIT 10) AS previous_page
ORDER BY id;

-- Página funda: o filtro vira Index Cond e o scan para em 10 linhas.
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM posts WHERE id > 900000 ORDER BY id LIMIT 10;

-- As mesmas profundidades do exemplo 01, agora por cursor, 3 execuções de cada.
CREATE TEMP TABLE cursor_runs AS
SELECT last_seen, attempt,
       perf_plan(format('SELECT * FROM posts WHERE id > %s ORDER BY id LIMIT 10', last_seen), 'ANALYZE, BUFFERS') AS run
FROM unnest(ARRAY[0, 10, 1000, 100000, 500000, 900000]) AS last_seen, generate_series(1, 3) AS attempt;

SELECT 'id > ' || last_seen AS cursor,
       max((run -> 'Plan' -> 'Plans' -> 0 ->> 'Actual Rows')::int) AS rows_read,
       max((run -> 'Plan' ->> 'Shared Hit Blocks')::int + (run -> 'Plan' ->> 'Shared Read Blocks')::int) AS pages_touched,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY (run ->> 'Execution Time')::float8)::numeric, 3) AS median_ms
FROM cursor_runs
GROUP BY last_seen ORDER BY last_seen;

SELECT perf_check(bool_and((run -> 'Plan' -> 'Plans' -> 0 ->> 'Actual Rows')::int = 10
                           AND (run -> 'Plan' ->> 'Shared Hit Blocks')::int + (run -> 'Plan' ->> 'Shared Read Blocks')::int <= 10),
                  'em toda profundidade, 10 linhas lidas e no máximo 10 páginas tocadas')
FROM cursor_runs;

-- A página anterior custa o mesmo: o índice é lido de trás para frente.
SELECT perf_check(scan ->> 'Node Type' = 'Index Scan' AND scan ->> 'Scan Direction' = 'Backward'
                  AND (scan ->> 'Actual Rows')::int = 10,
                  'página anterior: Index Scan Backward, 10 linhas lidas')
FROM (SELECT perf_plan('SELECT * FROM posts WHERE id < 900011 ORDER BY id DESC LIMIT 10', 'ANALYZE')
                 -> 'Plan' -> 'Plans' -> 0 AS scan) AS plan;
