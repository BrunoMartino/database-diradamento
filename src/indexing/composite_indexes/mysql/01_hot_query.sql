-- Índices compostos · MySQL · 01: a consulta quente, com dois índices simples e com o composto
--
-- "Os últimos 20 pedidos pagos de um cliente":
--
--   SELECT id, total, created_at FROM ci_orders
--   WHERE customer_id = 42 AND status = 'paid'
--   ORDER BY created_at DESC LIMIT 20;
--
-- Com um índice só em customer_id e outro só em status, o banco usa um, filtra
-- o resto na linha e ordena no final (filesort). Com
-- (customer_id, status, created_at) ele desce uma vez até o trecho exato e lê
-- 20 entradas já em ordem.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/indexing/composite_indexes/mysql/01_hot_query.sql

source src/indexing/composite_indexes/mysql/_helpers.sql
CALL ci_drop_indexes('ci_orders');

SELECT '== A. dois índices simples: (customer_id) e (status) ==' AS '';
ALTER TABLE ci_orders ADD INDEX ci_orders_customer_idx (customer_id), ADD INDEX ci_orders_status_idx (status);
ANALYZE TABLE ci_orders;
EXPLAIN SELECT id, total, created_at FROM ci_orders
WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20;
EXPLAIN FORMAT=JSON INTO @plan SELECT id, total, created_at FROM ci_orders
WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20;
CALL ci_check(JSON_VALUE(@plan, '$.query_block.ordering_operation.table.key') = 'ci_orders_customer_idx',
              'A: usa o índice de customer_id, confere o status na linha e ignora o índice de status');
CALL ci_check(JSON_VALUE(@plan, '$.query_block.ordering_operation.using_filesort') = 'true',
              'A: e ainda ordena no final (Using filesort)');
CALL ci_reads('SELECT COUNT(*) INTO @ci_sink FROM (SELECT id, total, created_at FROM ci_orders
               WHERE customer_id = 42 AND status = ''paid'' ORDER BY created_at DESC LIMIT 20) hot');
SET @reads_a = @ci_reads;

SELECT '== B. um índice composto (customer_id, status, created_at) ==' AS '';
CALL ci_drop_indexes('ci_orders');
ALTER TABLE ci_orders ADD INDEX ci_orders_customer_status_created_idx (customer_id, status, created_at);
ANALYZE TABLE ci_orders;
EXPLAIN SELECT id, total, created_at FROM ci_orders
WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20;
EXPLAIN FORMAT=JSON INTO @plan SELECT id, total, created_at FROM ci_orders
WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20;
CALL ci_check(JSON_VALUE(@plan, '$.query_block.ordering_operation.table.key') = 'ci_orders_customer_status_created_idx'
              AND JSON_VALUE(@plan, '$.query_block.ordering_operation.table.backward_index_scan') = 'true',
              'B: uma descida no composto, lido de trás para frente (Backward index scan)');
CALL ci_check(JSON_VALUE(@plan, '$.query_block.ordering_operation.using_filesort') = 'false',
              'B: sem filesort; o LIMIT para na vigésima entrada');
CALL ci_reads('SELECT COUNT(*) INTO @ci_sink FROM (SELECT id, total, created_at FROM ci_orders
               WHERE customer_id = 42 AND status = ''paid'' ORDER BY created_at DESC LIMIT 20) hot');
SET @reads_b = @ci_reads;

SELECT @reads_a AS entradas_de_indice_lidas_A, @reads_b AS entradas_de_indice_lidas_B;
CALL ci_check(@reads_a = 51 AND @reads_b = 20,
              'A lê as 50 entradas do cliente (e as 50 linhas) para ficar com 20; B lê só as 20 que devolve');
