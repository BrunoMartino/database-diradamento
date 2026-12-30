-- Índices compostos · MySQL · 03: a ordem das colunas (igualdade, ordenação, faixa)
--
-- Quatro medições sobre as regras de ordem, sempre em entradas de índice lidas:
--   1. entre duas colunas de igualdade, a ordem não muda a consulta que usa as
--      duas; muda quais outras consultas reaproveitam o prefixo;
--   2. coluna do ORDER BY antes da coluna de faixa: o banco lê em ordem e para no LIMIT;
--   3. a exceção: faixa muito seletiva rende mais antes da ordenação;
--   4. com duas faixas, só a primeira estreita o trecho; a segunda é conferida entrada por entrada.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/indexing/composite_indexes/mysql/03_column_order.sql

source src/indexing/composite_indexes/mysql/_helpers.sql
CALL ci_drop_indexes('ci_orders');

SELECT '== 1. igualdade + igualdade: (customer_id, status) contra (status, customer_id) ==' AS '';
ALTER TABLE ci_orders ADD INDEX ci_orders_customer_status_idx (customer_id, status);
ANALYZE TABLE ci_orders;
CALL ci_reads('SELECT COUNT(total) INTO @ci_sink FROM ci_orders WHERE customer_id = 42 AND status = ''paid''');
SET @both_cs = @ci_reads;
CALL ci_reads('SELECT COUNT(total) INTO @ci_sink FROM ci_orders WHERE customer_id = 42');
SET @only_customer_cs = @ci_reads + @ci_scan_reads;
CALL ci_drop_indexes('ci_orders');
ALTER TABLE ci_orders ADD INDEX ci_orders_status_customer_idx (status, customer_id);
ANALYZE TABLE ci_orders;
CALL ci_reads('SELECT COUNT(total) INTO @ci_sink FROM ci_orders WHERE customer_id = 42 AND status = ''paid''');
SET @both_sc = @ci_reads;
EXPLAIN SELECT * FROM ci_orders WHERE customer_id = 42;
CALL ci_reads('SELECT COUNT(total) INTO @ci_sink FROM ci_orders WHERE customer_id = 42');
SET @only_customer_sc = @ci_reads + @ci_scan_reads;
SELECT 'customer_id = 42 AND status = ''paid''' AS consulta, @both_cs AS `leituras com (customer_id, status)`, @both_sc AS `leituras com (status, customer_id)`
UNION ALL
SELECT 'só customer_id = 42', @only_customer_cs, @only_customer_sc;
CALL ci_check(@both_cs = @both_sc,
              'para a consulta com as duas igualdades, a ordem entre elas não muda o custo');
CALL ci_check(@only_customer_sc > 1000 * @only_customer_cs,
              'o que muda é o reaproveitamento: sem customer_id na frente, a consulta só por cliente vira full scan');

SELECT '== 2. ordenação antes da faixa: status = paid, total >= 500 (metade dos pedidos), ORDER BY created_at DESC LIMIT 20 ==' AS '';
SELECT '-- índice (status, total, created_at): igualdade, FAIXA, ordenação' AS '';
CALL ci_drop_indexes('ci_orders');
ALTER TABLE ci_orders ADD INDEX ci_orders_status_total_created_idx (status, total, created_at);
ANALYZE TABLE ci_orders;
EXPLAIN SELECT id, total, created_at FROM ci_orders
WHERE status = 'paid' AND total >= 500 ORDER BY created_at DESC LIMIT 20;
EXPLAIN FORMAT=JSON INTO @plan SELECT id, total, created_at FROM ci_orders
WHERE status = 'paid' AND total >= 500 ORDER BY created_at DESC LIMIT 20;
SET @wide_ers_filesort = JSON_VALUE(@plan, '$.query_block.ordering_operation.using_filesort');
CALL ci_reads('SELECT COUNT(*) INTO @ci_sink FROM (SELECT id, total, created_at FROM ci_orders
               WHERE status = ''paid'' AND total >= 500 ORDER BY created_at DESC LIMIT 20) q');
SET @wide_ers = @ci_reads;
CALL ci_reads('SELECT COUNT(*) INTO @ci_sink FROM (SELECT id, total, created_at FROM ci_orders
               WHERE status = ''paid'' AND total >= 999.8 ORDER BY created_at DESC LIMIT 20) q');
SET @narrow_ers = @ci_reads;
CALL ci_reads('SELECT COUNT(*) INTO @ci_sink FROM ci_orders
               WHERE status = ''paid'' AND total >= 500 AND created_at >= ''2026-12-31''');
SET @two_ranges_total_first = @ci_reads;

SELECT '-- índice (status, created_at, total): igualdade, ORDENAÇÃO, faixa' AS '';
CALL ci_drop_indexes('ci_orders');
ALTER TABLE ci_orders ADD INDEX ci_orders_status_created_total_idx (status, created_at, total);
ANALYZE TABLE ci_orders;
EXPLAIN SELECT id, total, created_at FROM ci_orders
WHERE status = 'paid' AND total >= 500 ORDER BY created_at DESC LIMIT 20;
EXPLAIN FORMAT=JSON INTO @plan SELECT id, total, created_at FROM ci_orders
WHERE status = 'paid' AND total >= 500 ORDER BY created_at DESC LIMIT 20;
SET @wide_esr_filesort = JSON_VALUE(@plan, '$.query_block.ordering_operation.using_filesort');
CALL ci_reads('SELECT COUNT(*) INTO @ci_sink FROM (SELECT id, total, created_at FROM ci_orders
               WHERE status = ''paid'' AND total >= 500 ORDER BY created_at DESC LIMIT 20) q');
SET @wide_esr = @ci_reads;
CALL ci_reads('SELECT COUNT(*) INTO @ci_sink FROM (SELECT id, total, created_at FROM ci_orders
               WHERE status = ''paid'' AND total >= 999.8 ORDER BY created_at DESC LIMIT 20) q');
SET @narrow_esr = @ci_reads;
CALL ci_reads('SELECT COUNT(*) INTO @ci_sink FROM ci_orders
               WHERE status = ''paid'' AND total >= 500 AND created_at >= ''2026-12-31''');
SET @two_ranges_created_first = @ci_reads;
CALL ci_drop_indexes('ci_orders');

SELECT 'total >= 500 (metade)' AS faixa, @wide_ers AS `entradas lidas: faixa antes da ordenação`, @wide_esr AS `entradas lidas: ordenação antes da faixa`
UNION ALL
SELECT 'total >= 999.8 (0,01%)', @narrow_ers, @narrow_esr;
CALL ci_check(@wide_esr_filesort = 'false' AND @wide_esr < 100,
              'ordenação antes da faixa: lê o índice na ordem pedida, sem filesort, e para ao completar 20 linhas');
CALL ci_check(@wide_ers_filesort = 'true' AND @wide_ers > 1000 * @wide_esr,
              'faixa antes da ordenação: lê todas as entradas da faixa e ordena (filesort)');

SELECT '== 3. a exceção: faixa muito seletiva (total >= 999.8) ==' AS '';
CALL ci_check(@narrow_ers < @narrow_esr / 100,
              'com faixa muito seletiva, a faixa antes da ordenação lê menos: são poucas linhas para achar e ordenar');

SELECT '== 4. duas faixas: status = paid, total >= 500 (metade) e created_at >= 2026-12-31 (um dia) ==' AS '';
SELECT @two_ranges_total_first AS `entradas lidas com (status, total, created_at)`,
       @two_ranges_created_first AS `entradas lidas com (status, created_at, total)`;
CALL ci_check(@two_ranges_total_first > 50 * @two_ranges_created_first,
              'só a primeira faixa estreita o trecho; por isso a faixa mais seletiva vem primeiro');
