-- Paginação · PostgreSQL · 04: cursor em coluna que repete precisa de desempate
--
-- Ordenar por created_at (três posts dividem cada minuto) e usar só
-- created_at como cursor perde linhas: "depois do minuto X" pula os posts
-- do minuto X que não couberam na página. O cursor precisa ser único:
-- (created_at, id), com a chave primária desempatando.
--
-- No PostgreSQL a comparação de tupla (created_at, id) > (x, y) vira
-- Index Cond no índice (created_at, id) e lê só a página. A forma
-- expandida, created_at > x OR (created_at = x AND id > y), devolve o
-- mesmo resultado mas vira Filter: o índice é percorrido desde o início.
-- (No MySQL é o contrário: ver mysql/04.)
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/pagination/postgresql/04_non_unique_order.sql

-- Página 1: a última linha é (00:03:00, id 10). O id 11 também é das 00:03.
SELECT id, created_at FROM posts ORDER BY created_at, id LIMIT 10;

-- Cursor só com created_at: começa no 12. O post 11 foi pulado.
SELECT id, created_at FROM posts WHERE created_at > '2026-01-01 00:03:00' ORDER BY created_at, id LIMIT 3;
SELECT perf_check((SELECT id FROM posts WHERE created_at > '2026-01-01 00:03:00' ORDER BY created_at, id LIMIT 1) = 12,
                  'cursor só com created_at: a página 2 começa no 12, o post 11 se perde');

-- Cursor com desempate: começa no 11.
SELECT id, created_at FROM posts WHERE (created_at, id) > ('2026-01-01 00:03:00', 10) ORDER BY created_at, id LIMIT 3;
SELECT perf_check((SELECT id FROM posts WHERE (created_at, id) > ('2026-01-01 00:03:00', 10)
                   ORDER BY created_at, id LIMIT 1) = 11
              AND (SELECT id FROM posts
                   WHERE created_at > '2026-01-01 00:03:00' OR (created_at = '2026-01-01 00:03:00' AND id > 10)
                   ORDER BY created_at, id LIMIT 1) = 11,
                  'cursor (created_at, id): a página 2 começa no 11, nas duas formas de escrever');

-- As duas formas numa página funda (depois do post 900000).
EXPLAIN (ANALYZE, BUFFERS)
SELECT * FROM posts
WHERE (created_at, id) > ('2026-07-28 08:00:00', 900000)
ORDER BY created_at, id LIMIT 10;

EXPLAIN (ANALYZE, BUFFERS)
SELECT * FROM posts
WHERE created_at > '2026-07-28 08:00:00' OR (created_at = '2026-07-28 08:00:00' AND id > 900000)
ORDER BY created_at, id LIMIT 10;

SELECT perf_check((scan ->> 'Actual Rows')::int = 10 AND scan ->> 'Index Cond' LIKE '%ROW(%' AND scan ->> 'Filter' IS NULL,
                  'tupla: Index Cond no índice (created_at, id), 10 linhas lidas')
FROM (SELECT perf_plan($$SELECT * FROM posts WHERE (created_at, id) > ('2026-07-28 08:00:00', 900000)
                         ORDER BY created_at, id LIMIT 10$$, 'ANALYZE') -> 'Plan' -> 'Plans' -> 0 AS scan) AS plan;

SELECT perf_check(scan ->> 'Filter' IS NOT NULL AND (scan ->> 'Rows Removed by Filter')::int > 890000,
                  'expandida: Filter, ' || (scan ->> 'Rows Removed by Filter') || ' linhas lidas e descartadas antes da página')
FROM (SELECT perf_plan($$SELECT * FROM posts
                         WHERE created_at > '2026-07-28 08:00:00' OR (created_at = '2026-07-28 08:00:00' AND id > 900000)
                         ORDER BY created_at, id LIMIT 10$$, 'ANALYZE') -> 'Plan' -> 'Plans' -> 0 AS scan) AS plan;
