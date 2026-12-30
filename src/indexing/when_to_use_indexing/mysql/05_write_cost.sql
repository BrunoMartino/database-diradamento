-- Quando usar índice · MySQL · 05: quanto cada índice custa na escrita, e o que ele devolve na leitura
--
-- Mede a regra "todo índice custa na escrita, mas é ínfimo comparado ao custo
-- de leitura". wi_orders começa com 500.000 linhas e recebe três lotes de
-- 100.000 linhas, um INSERT por lote, com 0, 1, 3 e 7 índices secundários
-- (a chave primária existe sempre). O tempo é a mediana dos três lotes.
-- Depois, a leitura: buscar os pedidos de um cliente com e sem o índice.
--
-- O tamanho dos índices não depende da carga da máquina. O tempo depende, e
-- o redo gerado é um contador global do servidor: os dois só valem como
-- ordem de grandeza, e com o servidor sem outra carga.
--
-- Rodar: tools/run src/indexing/when_to_use_indexing/mysql/05_write_cost.sql

source src/indexing/when_to_use_indexing/mysql/_helpers.sql

CALL wi_orders_build();

DROP TABLE IF EXISTS wi_write_cost;
CREATE TABLE wi_write_cost (
    indexes    INT PRIMARY KEY,   -- índices secundários na tabela
    insert_ms  DECIMAL(10, 0),    -- mediana de 3 inserts de 100.000 linhas
    redo_mb    DECIMAL(10, 1),    -- redo log gerado por um insert de 100.000 linhas
    indexes_mb DECIMAL(10, 1)     -- tamanho dos índices secundários com 800.000 linhas
);

DROP PROCEDURE IF EXISTS wi_measure_insert;
DELIMITER //
CREATE PROCEDURE wi_measure_insert(n_indexes INT)
BEGIN
    DECLARE a, b, c DOUBLE;
    DECLARE batch INT DEFAULT 0;
    CALL wi_orders_reset();
    IF n_indexes >= 1 THEN ALTER TABLE wi_orders ADD INDEX wi_orders_customer_id_idx (customer_id); END IF;
    IF n_indexes >= 3 THEN
        ALTER TABLE wi_orders ADD INDEX wi_orders_seller_id_idx (seller_id),
                              ADD INDEX wi_orders_product_id_idx (product_id);
    END IF;
    IF n_indexes >= 7 THEN
        ALTER TABLE wi_orders ADD INDEX wi_orders_created_on_idx (created_on),
                              ADD INDEX wi_orders_region_idx (region),
                              ADD INDEX wi_orders_status_idx (status),
                              ADD INDEX wi_orders_channel_idx (channel);
    END IF;
    WHILE batch <= 2 DO
        CALL wi_orders_insert(batch);
        SET c = b, b = a, a = @wi_ms;
        SET batch = batch + 1;
    END WHILE;
    ANALYZE TABLE wi_orders;
    INSERT INTO wi_write_cost
    SELECT n_indexes,
           a + b + c - GREATEST(a, b, c) - LEAST(a, b, c),
           @wi_redo_mb,
           COALESCE((SELECT SUM(stat_value) * @@innodb_page_size / 1024 / 1024
                     FROM mysql.innodb_index_stats
                     WHERE database_name = 'lab' AND table_name = 'wi_orders'
                       AND stat_name = 'size' AND index_name <> 'PRIMARY'), 0);
END//
DELIMITER ;

SELECT '== 1. inserts de 100.000 linhas numa tabela de 500.000, com 0, 1, 3 e 7 índices secundários ==' AS '';
CALL wi_measure_insert(0);
CALL wi_measure_insert(1);
CALL wi_measure_insert(3);
CALL wi_measure_insert(7);
SELECT indexes, insert_ms, redo_mb, indexes_mb,
       ROUND(insert_ms / FIRST_VALUE(insert_ms) OVER (ORDER BY indexes), 1) AS times_slower,
       ROUND((insert_ms - FIRST_VALUE(insert_ms) OVER (ORDER BY indexes)) * 1000 / 100000, 2) AS extra_us_per_row
FROM wi_write_cost ORDER BY indexes;
CALL wi_check((SELECT MIN(grows) FROM (SELECT indexes_mb > LAG(indexes_mb) OVER (ORDER BY indexes) AS grows
                                       FROM wi_write_cost) g WHERE grows IS NOT NULL) = 1,
              'cada índice a mais é mais uma árvore para manter: o espaço dos índices cresce a cada cenário');

SELECT '== 2. o que o índice devolve: pedidos de um cliente (40 linhas de 800.000) ==' AS '';
-- A tabela está com os 7 índices do último cenário.
EXPLAIN FORMAT=TREE SELECT * FROM wi_orders WHERE customer_id = 4242;
EXPLAIN FORMAT=TREE SELECT * FROM wi_orders IGNORE INDEX (wi_orders_customer_id_idx) WHERE customer_id = 4242;
FLUSH STATUS;
SELECT COUNT(total) INTO @wi_sink FROM wi_orders WHERE customer_id = 4242;
SELECT SUM(variable_value) INTO @idx_reads FROM performance_schema.session_status
WHERE variable_name IN ('Handler_read_key', 'Handler_read_next', 'Handler_read_rnd_next');
FLUSH STATUS;
SELECT COUNT(total) INTO @wi_sink FROM wi_orders IGNORE INDEX (wi_orders_customer_id_idx) WHERE customer_id = 4242;
SELECT SUM(variable_value) INTO @scan_reads FROM performance_schema.session_status
WHERE variable_name IN ('Handler_read_key', 'Handler_read_next', 'Handler_read_rnd_next');
CALL wi_time('SELECT COUNT(total) INTO @wi_sink FROM wi_orders WHERE customer_id = 4242');
SET @idx_ms = @wi_ms;
CALL wi_time('SELECT COUNT(total) INTO @wi_sink FROM wi_orders IGNORE INDEX (wi_orders_customer_id_idx) WHERE customer_id = 4242');
SET @scan_ms = @wi_ms;
SELECT 'com o índice em customer_id' AS plano, @idx_reads AS leituras_de_linha_ou_chave, @idx_ms AS ms_mediana_de_3
UNION ALL
SELECT 'sem o índice (full scan)', @scan_reads, @scan_ms;
CALL wi_check(@scan_reads > 1000 * @idx_reads, 'sem o índice, a mesma leitura examina mais de 1.000 vezes mais linhas');
