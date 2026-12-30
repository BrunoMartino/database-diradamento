-- Apoio dos exemplos desta pasta (não roda sozinho; cada exemplo inclui com "source").
--
--   CALL wi_check(ok, msg)   conferência: mostra "✔ msg" ou aborta o arquivo com erro
--   CALL wi_time(query)      executa a consulta 3 vezes e deixa a mediana em @wi_ms (milissegundos).
--                            A consulta não pode devolver linhas: use SELECT ... INTO @wi_sink.
--   CALL wi_orders_build()   recria wi_orders_base (500.000 linhas) e wi_orders_new (300.000), exemplos 05 e 06
--   CALL wi_orders_reset()   recria wi_orders a partir da base, sem índice secundário
--   CALL wi_orders_insert(n) insere em wi_orders o lote n (0, 1 ou 2) de 100.000 linhas novas; deixa o
--                            tempo em @wi_ms e o redo gerado em @wi_redo_mb (contador global do servidor)
--
-- Plano para conferir: EXPLAIN FORMAT=JSON INTO @plan SELECT ...; e depois
-- JSON_VALUE(@plan, '$.query_block.table.access_type') e '$.query_block.table.key'.

charset utf8mb4;

DROP PROCEDURE IF EXISTS wi_check;
DROP PROCEDURE IF EXISTS wi_time;
DROP PROCEDURE IF EXISTS wi_orders_build;
DROP PROCEDURE IF EXISTS wi_orders_reset;
DROP PROCEDURE IF EXISTS wi_orders_insert;

DELIMITER //

CREATE PROCEDURE wi_check(ok BOOLEAN, msg TEXT)
BEGIN
    DECLARE failure VARCHAR(128);
    IF ok IS NOT TRUE THEN
        SET failure = LEFT(CONCAT('não confere: ', msg), 128);
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = failure;
    END IF;
    SELECT msg AS `✔ conferido`;
END//

CREATE PROCEDURE wi_time(query TEXT)
BEGIN
    DECLARE started DATETIME(6);
    DECLARE a, b, c DOUBLE;
    DECLARE attempt INT DEFAULT 1;
    SET @wi_query = query;
    PREPARE wi_stmt FROM @wi_query;
    WHILE attempt <= 3 DO
        SET started = SYSDATE(6);
        EXECUTE wi_stmt;
        SET c = b, b = a, a = TIMESTAMPDIFF(MICROSECOND, started, SYSDATE(6)) / 1000;
        SET attempt = attempt + 1;
    END WHILE;
    DEALLOCATE PREPARE wi_stmt;
    SET @wi_ms = ROUND(a + b + c - GREATEST(a, b, c) - LEAST(a, b, c), 2);
END//

-- Linhas de wi_orders: sete colunas filtráveis, com valores espalhados por
-- fórmula (multiplicar o id por um primo e tirar o resto), para que os
-- inserts caiam em pontos diferentes de cada índice, como numa carga real.
-- Os divisores não têm fator comum entre si, para uma coluna não determinar a outra.
CREATE PROCEDURE wi_orders_build()
BEGIN
    SET SESSION cte_max_recursion_depth = 1000000;
    DROP TABLE IF EXISTS wi_orders_base, wi_orders_new;
    CREATE TABLE wi_orders_base (
        id          INT PRIMARY KEY,
        customer_id INT NOT NULL,
        seller_id   INT NOT NULL,
        product_id  INT NOT NULL,
        region      INT NOT NULL,
        channel     INT NOT NULL,
        status      VARCHAR(10) NOT NULL,
        created_on  DATE NOT NULL,
        total       DECIMAL(10, 2) NOT NULL
    ) ENGINE = InnoDB;
    INSERT INTO wi_orders_base
    WITH RECURSIVE seq (g) AS (SELECT 1 UNION ALL SELECT g + 1 FROM seq WHERE g < 800000)
    SELECT g,
           g * 7919 % 20000,
           g * 104729 % 1999,
           g * 1299709 % 4999,
           g * 31 % 27,
           g * 17 % 7,
           ELT(g % 11 + 1, 'new', 'paid', 'paid', 'paid', 'packed', 'shipped', 'shipped',
                           'delivered', 'delivered', 'delivered', 'canceled'),
           DATE_ADD('2026-01-01', INTERVAL g * 37 % 361 DAY),
           (g * 7907 % 99991) / 100
    FROM seq;
    CREATE TABLE wi_orders_new LIKE wi_orders_base;
    INSERT INTO wi_orders_new SELECT * FROM wi_orders_base WHERE id > 500000;
    DELETE FROM wi_orders_base WHERE id > 500000;
END//

CREATE PROCEDURE wi_orders_reset()
BEGIN
    DROP TABLE IF EXISTS wi_orders;
    CREATE TABLE wi_orders LIKE wi_orders_base;
    INSERT INTO wi_orders SELECT * FROM wi_orders_base;
END//

CREATE PROCEDURE wi_orders_insert(batch INT)
BEGIN
    DECLARE started DATETIME(6);
    DECLARE lsn BIGINT;
    SELECT variable_value INTO lsn FROM performance_schema.global_status
    WHERE variable_name = 'Innodb_redo_log_current_lsn';
    SET started = SYSDATE(6);
    INSERT INTO wi_orders SELECT * FROM wi_orders_new
    WHERE id BETWEEN 500001 + batch * 100000 AND 600000 + batch * 100000;
    SET @wi_ms = ROUND(TIMESTAMPDIFF(MICROSECOND, started, SYSDATE(6)) / 1000);
    SELECT ROUND((variable_value - lsn) / 1024 / 1024, 1) INTO @wi_redo_mb FROM performance_schema.global_status
    WHERE variable_name = 'Innodb_redo_log_current_lsn';
END//

DELIMITER ;
