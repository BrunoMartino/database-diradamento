-- Paginação · MySQL · 04: cursor em coluna que repete precisa de desempate
--
-- Ordenar por created_at (três posts dividem cada minuto) e usar só
-- created_at como cursor perde linhas: "depois do minuto X" pula os posts
-- do minuto X que não couberam na página. O cursor precisa ser único:
-- (created_at, id), com a chave primária desempatando.
--
-- Diferença para o PostgreSQL: no MySQL a comparação de tupla
-- (created_at, id) > (x, y) devolve o resultado certo, mas NÃO vira faixa
-- de índice: o índice é percorrido desde o início, como num offset. A
-- forma que usa a faixa é a expandida:
--   created_at > x OR (created_at = x AND id > y)
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/pagination/mysql/04_non_unique_order.sql

-- Página 1: a última linha é (00:03:00, id 10). O id 11 também é das 00:03.
SELECT id, created_at FROM posts ORDER BY created_at, id LIMIT 10;

-- Cursor só com created_at: começa no 12. O post 11 foi pulado.
SELECT id, created_at FROM posts WHERE created_at > '2026-01-01 00:03:00' ORDER BY created_at, id LIMIT 3;
SELECT perf_check((SELECT id FROM posts WHERE created_at > '2026-01-01 00:03:00' ORDER BY created_at, id LIMIT 1) = 12,
                  'cursor só com created_at: a página 2 começa no 12, o post 11 se perde') AS checked;

-- Cursor com desempate: começa no 11.
SELECT id, created_at FROM posts
WHERE created_at > '2026-01-01 00:03:00' OR (created_at = '2026-01-01 00:03:00' AND id > 10)
ORDER BY created_at, id LIMIT 3;
SELECT perf_check((SELECT id FROM posts
                   WHERE created_at > '2026-01-01 00:03:00' OR (created_at = '2026-01-01 00:03:00' AND id > 10)
                   ORDER BY created_at, id LIMIT 1) = 11
                  AND (SELECT id FROM posts WHERE (created_at, id) > ('2026-01-01 00:03:00', 10)
                       ORDER BY created_at, id LIMIT 1) = 11,
                  'cursor (created_at, id): a página 2 começa no 11, nas duas formas de escrever') AS checked;

-- As duas formas numa página funda (depois do post 900000).
EXPLAIN ANALYZE SELECT * FROM posts
WHERE (created_at, id) > ('2026-07-28 08:00:00', 900000)
ORDER BY created_at, id LIMIT 10;

EXPLAIN ANALYZE SELECT * FROM posts
WHERE created_at > '2026-07-28 08:00:00' OR (created_at = '2026-07-28 08:00:00' AND id > 900000)
ORDER BY created_at, id LIMIT 10;

DROP TEMPORARY TABLE IF EXISTS perf_measurements;
CALL perf_measure('tupla: (created_at, id) > (x, y)',
                  'SELECT * FROM posts WHERE (created_at, id) > (''2026-07-28 08:00:00'', 900000) ORDER BY created_at, id LIMIT 10');
CALL perf_measure('expandida: created_at > x OR (created_at = x AND id > y)',
                  'SELECT * FROM posts WHERE created_at > ''2026-07-28 08:00:00'' OR (created_at = ''2026-07-28 08:00:00'' AND id > 900000) ORDER BY created_at, id LIMIT 10');

SELECT label AS cursor_form, MAX(rows_read) AS index_reads, MAX(CASE WHEN position = 2 THEN ms END) AS median_ms
FROM (SELECT *, ROW_NUMBER() OVER (PARTITION BY label ORDER BY ms) AS position FROM perf_measurements) AS ranked
GROUP BY label ORDER BY MIN(seq);

SELECT MIN(rows_read) INTO @tuple_reads    FROM perf_measurements WHERE label LIKE 'tupla%';
SELECT MAX(rows_read) INTO @expanded_reads FROM perf_measurements WHERE label LIKE 'expandida%';
SELECT perf_check(@tuple_reads = 900011 AND @expanded_reads = 11,
                  'tupla: 900011 leituras de índice; expandida: 11') AS checked;
