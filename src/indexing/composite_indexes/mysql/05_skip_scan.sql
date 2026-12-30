-- Índices compostos · MySQL · 05: skip scan
--
-- Skip scan é usar um índice composto sem filtrar pela primeira coluna,
-- pulando de valor em valor dela. O MySQL tem isso desde o 8.0.13, com uma
-- restrição que muda o desenho: só vale quando a consulta é respondida
-- inteira pelo índice (covering). Com SELECT *, o plano é full scan.
--
-- O que este arquivo mede no MySQL 8.4:
--   1. índice (status, created_at), faixa só em created_at, consulta covering:
--      "Using index for skip scan";
--   2. a mesma consulta com SELECT *: full scan;
--   3. o ganho: o mesmo covering com o skip scan desligado por hint;
--   4. índice (customer_id, status, created_at), filtro só em status, consulta
--      covering: o MySQL também escolhe skip scan, pulando 20.000 clientes.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/indexing/composite_indexes/mysql/05_skip_scan.sql

source src/indexing/composite_indexes/mysql/_helpers.sql
CALL ci_drop_indexes('ci_orders');
ALTER TABLE ci_orders ADD INDEX ci_orders_status_created_idx (status, created_at);
ANALYZE TABLE ci_orders;

SELECT '== 1. índice (status, created_at), faixa só em created_at, consulta covering ==' AS '';
EXPLAIN SELECT id, status, created_at FROM ci_orders
WHERE created_at >= '2026-06-01' AND created_at < '2026-06-02';
EXPLAIN FORMAT=JSON INTO @plan SELECT id, status, created_at FROM ci_orders
WHERE created_at >= '2026-06-01' AND created_at < '2026-06-02';
CALL ci_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'range'
              AND JSON_VALUE(@plan, '$.query_block.table.using_index_for_skip_scan') = 'true',
              'covering: Using index for skip scan no índice (status, created_at)');

SELECT '== 2. a mesma faixa com SELECT * ==' AS '';
EXPLAIN SELECT * FROM ci_orders WHERE created_at >= '2026-06-01' AND created_at < '2026-06-02';
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM ci_orders
WHERE created_at >= '2026-06-01' AND created_at < '2026-06-02';
CALL ci_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'ALL',
              'SELECT *: sem skip scan, full scan (ALL); a restrição é a consulta caber no índice');

SELECT '== 3. o ganho do skip scan: a consulta covering com e sem ele ==' AS '';
CALL ci_reads('SELECT COUNT(*) INTO @ci_sink FROM (SELECT id, status, created_at FROM ci_orders
               WHERE created_at >= ''2026-06-01'' AND created_at < ''2026-06-02'') q');
SET @skip_reads = @ci_reads;
CALL ci_time('SELECT COUNT(*) INTO @ci_sink FROM (SELECT id, status, created_at FROM ci_orders
              WHERE created_at >= ''2026-06-01'' AND created_at < ''2026-06-02'') q');
SET @skip_ms = @ci_ms;
CALL ci_reads('SELECT COUNT(*) INTO @ci_sink FROM (SELECT /*+ NO_SKIP_SCAN(ci_orders) */ id, status, created_at FROM ci_orders
               WHERE created_at >= ''2026-06-01'' AND created_at < ''2026-06-02'') q');
SET @noskip_reads = @ci_reads;
CALL ci_time('SELECT COUNT(*) INTO @ci_sink FROM (SELECT /*+ NO_SKIP_SCAN(ci_orders) */ id, status, created_at FROM ci_orders
              WHERE created_at >= ''2026-06-01'' AND created_at < ''2026-06-02'') q');
SELECT 'com skip scan' AS plano, @skip_reads AS entradas_de_indice_lidas, @skip_ms AS ms_mediana_de_3
UNION ALL
SELECT 'sem skip scan (hint NO_SKIP_SCAN): índice inteiro', @noskip_reads, @ci_ms;
CALL ci_check(@noskip_reads > 1000000 AND @skip_reads < 10000,
              'sem skip scan o índice é lido inteiro (1.100.000 entradas); com ele, só as da faixa em cada status');

SELECT '== 4. índice (customer_id, status, created_at), filtro só em status, consulta covering ==' AS '';
CALL ci_drop_indexes('ci_orders');
ALTER TABLE ci_orders ADD INDEX ci_orders_customer_status_created_idx (customer_id, status, created_at);
ANALYZE TABLE ci_orders;
EXPLAIN SELECT customer_id, created_at FROM ci_orders WHERE status = 'pending';
EXPLAIN FORMAT=JSON INTO @plan SELECT customer_id, created_at FROM ci_orders WHERE status = 'pending';
CALL ci_check(JSON_VALUE(@plan, '$.query_block.table.using_index_for_skip_scan') = 'true',
              'o MySQL escolhe skip scan também aqui, pulando customer_id (20.000 valores distintos)');
CALL ci_reads('SELECT COUNT(*) INTO @ci_sink FROM (SELECT customer_id, created_at FROM ci_orders WHERE status = ''pending'') q');
SET @skip_reads = @ci_reads;
CALL ci_time('SELECT COUNT(*) INTO @ci_sink FROM (SELECT customer_id, created_at FROM ci_orders WHERE status = ''pending'') q');
SET @skip_ms = @ci_ms;
CALL ci_reads('SELECT COUNT(*) INTO @ci_sink FROM (SELECT /*+ NO_SKIP_SCAN(ci_orders) */ customer_id, created_at FROM ci_orders WHERE status = ''pending'') q');
SET @noskip_reads = @ci_reads;
CALL ci_time('SELECT COUNT(*) INTO @ci_sink FROM (SELECT /*+ NO_SKIP_SCAN(ci_orders) */ customer_id, created_at FROM ci_orders WHERE status = ''pending'') q');
SELECT 'com skip scan' AS plano, @skip_reads AS entradas_de_indice_lidas, @skip_ms AS ms_mediana_de_3
UNION ALL
SELECT 'sem skip scan (hint NO_SKIP_SCAN): índice inteiro', @noskip_reads, @ci_ms;
CALL ci_check(@skip_reads < @noskip_reads,
              'pulando cliente a cliente o banco lê menos entradas que varrendo o índice inteiro');
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM ci_orders WHERE status = 'pending';
CALL ci_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'ALL',
              'e com SELECT * continua full scan: skip scan não é base para desenhar o índice');
