-- Apoio dos exemplos desta pasta (não roda sozinho; cada exemplo inclui com "source").
--
--   CALL ci_check(ok, msg)        conferência: mostra "✔ msg" ou aborta o arquivo com erro
--   CALL ci_reads(query)          executa a consulta e deixa em @ci_reads quantas entradas de índice o
--                                 servidor recebeu do InnoDB (contadores Handler_read_key, _next, _prev,
--                                 _first e _last) e em @ci_scan_reads as linhas lidas por varredura
--                                 (Handler_read_rnd_next, que também conta a leitura de tabelas derivadas)
--   CALL ci_time(query)           executa a consulta 3 vezes e deixa a mediana em @ci_ms (milissegundos)
--   CALL ci_drop_indexes(tabela)  remove todos os índices secundários da tabela (a chave primária fica)
--
-- Em ci_reads e ci_time a consulta não pode devolver linhas: use SELECT ... INTO @ci_sink.
-- Plano para conferir: EXPLAIN FORMAT=JSON INTO @plan SELECT ...; e depois
-- JSON_VALUE(@plan, '$.query_block.table.access_type'), '$...key', '$...key_length'.

charset utf8mb4;

DROP PROCEDURE IF EXISTS ci_check;
DROP PROCEDURE IF EXISTS ci_reads;
DROP PROCEDURE IF EXISTS ci_time;
DROP PROCEDURE IF EXISTS ci_drop_indexes;

DELIMITER //

CREATE PROCEDURE ci_check(ok BOOLEAN, msg TEXT)
BEGIN
    DECLARE failure VARCHAR(128);
    IF ok IS NOT TRUE THEN
        SET failure = LEFT(CONCAT('não confere: ', msg), 128);
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = failure;
    END IF;
    SELECT msg AS `✔ conferido`;
END//

CREATE PROCEDURE ci_reads(query TEXT)
BEGIN
    SET @ci_query = query;
    PREPARE ci_stmt FROM @ci_query;
    FLUSH STATUS;
    EXECUTE ci_stmt;
    SELECT SUM(IF(variable_name = 'Handler_read_rnd_next', 0, variable_value)),
           SUM(IF(variable_name = 'Handler_read_rnd_next', variable_value, 0))
    INTO @ci_reads, @ci_scan_reads
    FROM performance_schema.session_status
    WHERE variable_name IN ('Handler_read_first', 'Handler_read_key', 'Handler_read_last',
                            'Handler_read_next', 'Handler_read_prev', 'Handler_read_rnd_next');
    DEALLOCATE PREPARE ci_stmt;
END//

CREATE PROCEDURE ci_time(query TEXT)
BEGIN
    DECLARE started DATETIME(6);
    DECLARE a, b, c DOUBLE;
    DECLARE attempt INT DEFAULT 1;
    SET @ci_query = query;
    PREPARE ci_stmt FROM @ci_query;
    WHILE attempt <= 3 DO
        SET started = SYSDATE(6);
        EXECUTE ci_stmt;
        SET c = b, b = a, a = TIMESTAMPDIFF(MICROSECOND, started, SYSDATE(6)) / 1000;
        SET attempt = attempt + 1;
    END WHILE;
    DEALLOCATE PREPARE ci_stmt;
    SET @ci_ms = ROUND(a + b + c - GREATEST(a, b, c) - LEAST(a, b, c), 2);
END//

CREATE PROCEDURE ci_drop_indexes(target VARCHAR(64))
BEGIN
    DECLARE drops TEXT;
    SELECT GROUP_CONCAT(DISTINCT CONCAT('DROP INDEX `', index_name, '`') SEPARATOR ', ') INTO drops
    FROM information_schema.statistics
    WHERE table_schema = DATABASE() AND table_name = target AND index_name <> 'PRIMARY';
    IF drops IS NOT NULL THEN
        SET @ci_query = CONCAT('ALTER TABLE `', target, '` ', drops);
        PREPARE ci_stmt FROM @ci_query;
        EXECUTE ci_stmt;
        DEALLOCATE PREPARE ci_stmt;
    END IF;
END//

DELIMITER ;
