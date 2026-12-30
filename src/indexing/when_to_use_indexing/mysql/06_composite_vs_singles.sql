-- Quando usar índice · MySQL · 06: um índice composto contra sete índices simples
--
-- Mede a regra "um índice composto é sempre melhor que 7 índices simples" na
-- consulta para a qual o composto foi desenhado:
--
--   SELECT * FROM wi_orders
--   WHERE seller_id = 77 AND status = 'paid'
--   ORDER BY created_on DESC LIMIT 20;
--
-- Cenário A: um índice simples em cada uma das 7 colunas filtráveis.
-- Cenário B: um índice composto (seller_id, status, created_on).
-- Compara tamanho, custo de escrita (insert de 100.000 linhas) e o plano.
-- No fim, o limite da regra: uma consulta fora do prefixo do composto.
--
-- Rodar: tools/run src/indexing/when_to_use_indexing/mysql/06_composite_vs_singles.sql

source src/indexing/when_to_use_indexing/mysql/_helpers.sql

CALL wi_orders_build();

DROP TABLE IF EXISTS wi_index_sets;
CREATE TABLE wi_index_sets (
    scenario   VARCHAR(20) PRIMARY KEY,
    indexes_mb DECIMAL(10, 1),   -- tamanho dos índices secundários com 600.000 linhas
    insert_ms  DECIMAL(10, 0),   -- insert de 100.000 linhas (uma execução)
    redo_mb    DECIMAL(10, 1),   -- redo log gerado pelo insert (contador global)
    hot_reads  BIGINT,           -- entradas de índice lidas pela consulta quente
    hot_sort   VARCHAR(5)        -- o plano da consulta quente tem filesort?
);

DROP PROCEDURE IF EXISTS wi_measure_set;
DELIMITER //
CREATE PROCEDURE wi_measure_set(scenario VARCHAR(20))
BEGIN
    DECLARE row_reads BIGINT;
    CALL wi_orders_insert(0);
    ANALYZE TABLE wi_orders;
    FLUSH STATUS;
    SELECT COUNT(*) INTO @wi_sink FROM (
        SELECT * FROM wi_orders WHERE seller_id = 77 AND status = 'paid' ORDER BY created_on DESC LIMIT 20) hot;
    -- Handler_read_rnd_next fica de fora: ele só conta a leitura da tabela derivada "hot".
    SELECT SUM(variable_value) INTO row_reads FROM performance_schema.session_status
    WHERE variable_name IN ('Handler_read_key', 'Handler_read_next', 'Handler_read_prev');
    EXPLAIN FORMAT=JSON INTO @plan
    SELECT * FROM wi_orders WHERE seller_id = 77 AND status = 'paid' ORDER BY created_on DESC LIMIT 20;
    INSERT INTO wi_index_sets
    SELECT scenario,
           (SELECT SUM(stat_value) * @@innodb_page_size / 1024 / 1024 FROM mysql.innodb_index_stats
            WHERE database_name = 'lab' AND table_name = 'wi_orders' AND stat_name = 'size' AND index_name <> 'PRIMARY'),
           @wi_ms, @wi_redo_mb, row_reads,
           COALESCE(JSON_VALUE(@plan, '$.query_block.ordering_operation.using_filesort'), 'false');
END//
DELIMITER ;

SELECT '== A. sete índices simples ==' AS '';
CALL wi_orders_reset();
ALTER TABLE wi_orders
    ADD INDEX wi_orders_customer_id_idx (customer_id),
    ADD INDEX wi_orders_seller_id_idx (seller_id),
    ADD INDEX wi_orders_product_id_idx (product_id),
    ADD INDEX wi_orders_created_on_idx (created_on),
    ADD INDEX wi_orders_region_idx (region),
    ADD INDEX wi_orders_status_idx (status),
    ADD INDEX wi_orders_channel_idx (channel);
CALL wi_measure_set('A: 7 simples');
EXPLAIN SELECT * FROM wi_orders WHERE seller_id = 77 AND status = 'paid' ORDER BY created_on DESC LIMIT 20;
CALL wi_check((SELECT hot_sort FROM wi_index_sets WHERE scenario = 'A: 7 simples') = 'true',
              'A: o banco acha as linhas por índices simples e ainda precisa ordenar (Using filesort)');
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM wi_orders WHERE product_id = 1234;
CALL wi_check(JSON_VALUE(@plan, '$.query_block.table.key') = 'wi_orders_product_id_idx',
              'A: a consulta por product_id, fora do desenho do composto, usa o índice simples da coluna');

SELECT '== B. um índice composto (seller_id, status, created_on) ==' AS '';
CALL wi_orders_reset();
ALTER TABLE wi_orders ADD INDEX wi_orders_seller_status_created_idx (seller_id, status, created_on);
CALL wi_measure_set('B: 1 composto');
EXPLAIN SELECT * FROM wi_orders WHERE seller_id = 77 AND status = 'paid' ORDER BY created_on DESC LIMIT 20;
EXPLAIN FORMAT=JSON INTO @plan
SELECT * FROM wi_orders WHERE seller_id = 77 AND status = 'paid' ORDER BY created_on DESC LIMIT 20;
CALL wi_check(JSON_VALUE(@plan, '$.query_block.ordering_operation.table.key') = 'wi_orders_seller_status_created_idx'
              AND JSON_VALUE(@plan, '$.query_block.ordering_operation.using_filesort') = 'false',
              'B: uma descida no composto, lido de trás para frente, já na ordem pedida: sem filesort');
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM wi_orders WHERE product_id = 1234;
CALL wi_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'ALL',
              'B: o limite da regra: a consulta por product_id fica sem índice e vira full scan');

SELECT '== comparação ==' AS '';
SELECT scenario, indexes_mb, redo_mb, insert_ms, hot_reads, hot_sort FROM wi_index_sets ORDER BY scenario;
CALL wi_check((SELECT indexes_mb FROM wi_index_sets WHERE scenario LIKE 'A%')
              > (SELECT indexes_mb FROM wi_index_sets WHERE scenario LIKE 'B%'),
              'os 7 simples juntos ocupam mais espaço que o composto');
CALL wi_check((SELECT hot_reads FROM wi_index_sets WHERE scenario LIKE 'A%')
              > 3 * (SELECT hot_reads FROM wi_index_sets WHERE scenario LIKE 'B%'),
              'a consulta quente lê mais de 3 vezes mais entradas de índice (e linhas) com os 7 simples');
