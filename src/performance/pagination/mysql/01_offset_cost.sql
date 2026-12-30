-- Paginação · MySQL · 01: OFFSET lê e descarta tudo o que pula
--
-- Cada página pede LIMIT 10 e um ponto de início. Com OFFSET o banco não
-- "vai direto" para a linha N: percorre o índice desde o começo, lê N
-- linhas, joga fora e devolve as 10 seguintes. O custo cresce com a
-- profundidade da página.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/pagination/mysql/01_offset_cost.sql

-- Página 1 e página 90.001: o rows do "Index scan" é o que foi lido.
EXPLAIN ANALYZE SELECT * FROM posts ORDER BY id LIMIT 10 OFFSET 0;
EXPLAIN ANALYZE SELECT * FROM posts ORDER BY id LIMIT 10 OFFSET 900000;

-- A mesma medição em várias profundidades: 3 execuções de cada.
DROP TEMPORARY TABLE IF EXISTS perf_measurements;
CALL perf_measure('offset 0',      'SELECT * FROM posts ORDER BY id LIMIT 10 OFFSET 0');
CALL perf_measure('offset 10',     'SELECT * FROM posts ORDER BY id LIMIT 10 OFFSET 10');
CALL perf_measure('offset 1000',   'SELECT * FROM posts ORDER BY id LIMIT 10 OFFSET 1000');
CALL perf_measure('offset 100000', 'SELECT * FROM posts ORDER BY id LIMIT 10 OFFSET 100000');
CALL perf_measure('offset 500000', 'SELECT * FROM posts ORDER BY id LIMIT 10 OFFSET 500000');
CALL perf_measure('offset 900000', 'SELECT * FROM posts ORDER BY id LIMIT 10 OFFSET 900000');

SELECT label AS page, MAX(rows_read) AS index_reads, MAX(CASE WHEN position = 2 THEN ms END) AS median_ms
FROM (SELECT *, ROW_NUMBER() OVER (PARTITION BY label ORDER BY ms) AS position FROM perf_measurements) AS ranked
GROUP BY label ORDER BY MIN(seq);

SELECT MAX(rows_read) INTO @first_page  FROM perf_measurements WHERE label = 'offset 0';
SELECT MIN(rows_read) INTO @page_101    FROM perf_measurements WHERE label = 'offset 1000';
SELECT MIN(rows_read) INTO @page_90001  FROM perf_measurements WHERE label = 'offset 900000';
SELECT perf_check(@first_page = 11 AND @page_101 = 1011 AND @page_90001 = 900011,
                  'leituras de índice = offset + 10 da página + 1 para posicionar: 11, 1011 e 900011') AS checked;
