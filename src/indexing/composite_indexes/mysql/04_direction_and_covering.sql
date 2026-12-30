-- Índices compostos · MySQL · 04: direção (ASC/DESC) e covering ("Using index")
--
-- Direção: o índice (customer_id, status, created_at) atende ORDER BY nos dois
-- sentidos (Backward index scan). Só precisa de DESC na criação quando o
-- ORDER BY mistura direções.
--
-- Covering: se tudo que a consulta pede está no índice, a linha não é
-- visitada ("Using index" no Extra). O InnoDB não tem INCLUDE: a coluna a mais
-- entra na chave. Em compensação, todo índice secundário já carrega a chave
-- primária, então o id vem de brinde.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/indexing/composite_indexes/mysql/04_direction_and_covering.sql

source src/indexing/composite_indexes/mysql/_helpers.sql
CALL ci_drop_indexes('ci_orders');
ALTER TABLE ci_orders ADD INDEX ci_orders_customer_status_created_idx (customer_id, status, created_at);
ANALYZE TABLE ci_orders;

SELECT '== 1. ORDER BY em uma direção só: o mesmo índice serve para ASC e DESC ==' AS '';
EXPLAIN FORMAT=JSON INTO @plan
SELECT * FROM ci_orders WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at LIMIT 5;
CALL ci_check(JSON_VALUE(@plan, '$.query_block.ordering_operation.using_filesort') = 'false'
              AND JSON_VALUE(@plan, '$.query_block.ordering_operation.table.backward_index_scan') IS NULL,
              'ORDER BY created_at ASC: lê o índice para frente, sem filesort');
EXPLAIN FORMAT=JSON INTO @plan
SELECT * FROM ci_orders WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 5;
CALL ci_check(JSON_VALUE(@plan, '$.query_block.ordering_operation.using_filesort') = 'false'
              AND JSON_VALUE(@plan, '$.query_block.ordering_operation.table.backward_index_scan') = 'true',
              'ORDER BY created_at DESC: Backward index scan no mesmo índice, sem filesort');

SELECT '== 2. ORDER BY com direções misturadas: status ASC, created_at DESC ==' AS '';
EXPLAIN SELECT * FROM ci_orders WHERE customer_id = 0 ORDER BY status ASC, created_at DESC LIMIT 20;
EXPLAIN FORMAT=JSON INTO @plan
SELECT * FROM ci_orders WHERE customer_id = 0 ORDER BY status ASC, created_at DESC LIMIT 20;
CALL ci_check(JSON_VALUE(@plan, '$.query_block.ordering_operation.using_filesort') = 'true',
              'índice todo ASC: o plano precisa ordenar (Using filesort)');
CALL ci_reads('SELECT COUNT(*) INTO @ci_sink FROM (SELECT * FROM ci_orders WHERE customer_id = 0
               ORDER BY status ASC, created_at DESC LIMIT 20) q');
SET @mixed_plain = @ci_reads;
ALTER TABLE ci_orders ADD INDEX ci_orders_customer_status_created_desc_idx (customer_id, status ASC, created_at DESC);
ANALYZE TABLE ci_orders;
EXPLAIN SELECT * FROM ci_orders WHERE customer_id = 0 ORDER BY status ASC, created_at DESC LIMIT 20;
EXPLAIN FORMAT=JSON INTO @plan
SELECT * FROM ci_orders WHERE customer_id = 0 ORDER BY status ASC, created_at DESC LIMIT 20;
CALL ci_check(JSON_VALUE(@plan, '$.query_block.ordering_operation.using_filesort') = 'false'
              AND JSON_VALUE(@plan, '$.query_block.ordering_operation.table.key') = 'ci_orders_customer_status_created_desc_idx',
              'índice declarado (status ASC, created_at DESC): lê na ordem pedida, sem filesort');
CALL ci_reads('SELECT COUNT(*) INTO @ci_sink FROM (SELECT * FROM ci_orders WHERE customer_id = 0
               ORDER BY status ASC, created_at DESC LIMIT 20) q');
SELECT @mixed_plain AS `entradas lidas: índice todo ASC`, @ci_reads AS `entradas lidas: direção declarada`;
CALL ci_check(@mixed_plain > 100000 AND @ci_reads = 20,
              'sem a direção declarada, o banco lê os 100.050 pedidos do cliente para ordenar; com ela, 20');
ALTER TABLE ci_orders DROP INDEX ci_orders_customer_status_created_desc_idx;

SELECT '== 3. covering: a consulta quente pede id, total e created_at ==' AS '';
EXPLAIN SELECT id, total, created_at FROM ci_orders
WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20;
EXPLAIN FORMAT=JSON INTO @plan SELECT id, total, created_at FROM ci_orders
WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20;
CALL ci_check(JSON_VALUE(@plan, '$.query_block.ordering_operation.table.using_index') IS NULL,
              'índice (customer_id, status, created_at): falta o total, então a linha é visitada');
EXPLAIN FORMAT=JSON INTO @plan SELECT id, created_at FROM ci_orders
WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20;
CALL ci_check(JSON_VALUE(@plan, '$.query_block.ordering_operation.table.using_index') = 'true',
              'SELECT id, created_at já é covering: o id (chave primária) está em todo índice secundário');
SELECT stat_value * @@innodb_page_size INTO @size_plain FROM mysql.innodb_index_stats
WHERE database_name = 'lab' AND table_name = 'ci_orders'
  AND index_name = 'ci_orders_customer_status_created_idx' AND stat_name = 'size';

SELECT '-- total entra como quarta coluna da chave' AS '';
CALL ci_drop_indexes('ci_orders');
ALTER TABLE ci_orders ADD INDEX ci_orders_covering_idx (customer_id, status, created_at, total);
ANALYZE TABLE ci_orders;
EXPLAIN SELECT id, total, created_at FROM ci_orders
WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20;
EXPLAIN FORMAT=JSON INTO @plan SELECT id, total, created_at FROM ci_orders
WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20;
CALL ci_check(JSON_VALUE(@plan, '$.query_block.ordering_operation.table.using_index') = 'true'
              AND JSON_VALUE(@plan, '$.query_block.ordering_operation.using_filesort') = 'false',
              'com total na chave: Using index, sem visita à linha e sem filesort');
SELECT stat_value * @@innodb_page_size INTO @size_covering FROM mysql.innodb_index_stats
WHERE database_name = 'lab' AND table_name = 'ci_orders'
  AND index_name = 'ci_orders_covering_idx' AND stat_name = 'size';
SELECT ROUND(@size_plain / 1024 / 1024, 1) AS `índice sem total (MB)`, ROUND(@size_covering / 1024 / 1024, 1) AS `índice com total (MB)`;
CALL ci_check(@size_covering > @size_plain, 'o preço do covering: o índice fica maior');
