-- Paginação · MySQL · 02: cursor lê só a página
--
-- No lugar de contar linhas puladas, a query diz onde a página anterior
-- parou: WHERE id > <último id visto>. O índice desce direto nesse ponto
-- e lê 10 linhas, em qualquer profundidade. O id é o "cursor".
-- O que se perde: não existe "ir para a página N", só próxima e anterior.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/pagination/mysql/02_cursor_cost.sql

-- Primeira página: sem cursor ainda. O último id devolvido é 10.
SELECT id, title FROM posts ORDER BY id LIMIT 10;

-- Próxima: começa logo depois do último id visto.
SELECT id, title FROM posts WHERE id > 10 ORDER BY id LIMIT 10;

-- Anterior (estando na página 11 a 20): as 10 antes do primeiro id visto,
-- lidas de trás para frente e reordenadas.
SELECT id, title FROM (SELECT id, title FROM posts WHERE id < 11 ORDER BY id DESC LIMIT 10) AS previous_page
ORDER BY id;

-- Página funda: o plano é uma faixa do índice que para em 10 linhas.
EXPLAIN ANALYZE SELECT * FROM posts WHERE id > 900000 ORDER BY id LIMIT 10;

-- As mesmas profundidades do exemplo 01, agora por cursor: 3 execuções de cada.
DROP TEMPORARY TABLE IF EXISTS perf_measurements;
CALL perf_measure('id > 0',       'SELECT * FROM posts WHERE id > 0 ORDER BY id LIMIT 10');
CALL perf_measure('id > 10',      'SELECT * FROM posts WHERE id > 10 ORDER BY id LIMIT 10');
CALL perf_measure('id > 1000',    'SELECT * FROM posts WHERE id > 1000 ORDER BY id LIMIT 10');
CALL perf_measure('id > 100000',  'SELECT * FROM posts WHERE id > 100000 ORDER BY id LIMIT 10');
CALL perf_measure('id > 500000',  'SELECT * FROM posts WHERE id > 500000 ORDER BY id LIMIT 10');
CALL perf_measure('id > 900000',  'SELECT * FROM posts WHERE id > 900000 ORDER BY id LIMIT 10');
CALL perf_measure('id < 900011 (anterior)', 'SELECT * FROM posts WHERE id < 900011 ORDER BY id DESC LIMIT 10');

SELECT label AS page, MAX(rows_read) AS index_reads, MAX(CASE WHEN position = 2 THEN ms END) AS median_ms
FROM (SELECT *, ROW_NUMBER() OVER (PARTITION BY label ORDER BY ms) AS position FROM perf_measurements) AS ranked
GROUP BY label ORDER BY MIN(seq);

SELECT MAX(rows_read) INTO @most_reads FROM perf_measurements;
SELECT perf_check(@most_reads = 10, 'em toda profundidade, 10 leituras de índice por página') AS checked;
