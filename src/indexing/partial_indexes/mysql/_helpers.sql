-- Índices parciais · MySQL · apoio (não roda sozinho)
--
-- Incluído no topo dos exemplos da pasta com
--   source src/indexing/partial_indexes/mysql/_helpers.sql
-- Cria a conferência (pi_check), três funções curtas de leitura do plano e
-- do tamanho dos índices, a medição de redo log (pi_redo) e duas procedures
-- de limpeza (o MySQL não tem DROP INDEX IF EXISTS).

-- Sem isso o cliente mysql desalinha as tabelas que têm acento.
charset utf8mb4;

DROP PROCEDURE IF EXISTS pi_check;
DROP FUNCTION IF EXISTS pi_plan_type;
DROP FUNCTION IF EXISTS pi_plan_key;
DROP FUNCTION IF EXISTS pi_leaf_pages;
DROP PROCEDURE IF EXISTS pi_redo;
DROP PROCEDURE IF EXISTS pi_drop_index;
DROP PROCEDURE IF EXISTS pi_drop_column;

DELIMITER //

-- Conferência: erro quando a condição não vale, linha "✔" quando vale.
CREATE PROCEDURE pi_check(ok BOOLEAN, msg TEXT)
BEGIN
    IF ok IS NOT TRUE THEN
        SET @pi_message = LEFT(CONCAT('não confere: ', msg), 128);
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = @pi_message;
    END IF;
    SELECT msg AS `✔ conferido`;
END//

-- Tipo de acesso (ALL, ref, range...) de um plano guardado com
-- EXPLAIN FORMAT=JSON INTO @plan.
CREATE FUNCTION pi_plan_type(plan JSON) RETURNS VARCHAR(64) DETERMINISTIC
    RETURN JSON_UNQUOTE(JSON_EXTRACT(plan, '$.query_block.table.access_type'))//

-- Índice escolhido no plano ('' quando nenhum).
CREATE FUNCTION pi_plan_key(plan JSON) RETURNS VARCHAR(64) DETERMINISTIC
    RETURN COALESCE(JSON_UNQUOTE(JSON_EXTRACT(plan, '$.query_block.table.key')), '')//

-- Páginas-folha (16 kB cada) de um índice, pelas estatísticas persistentes
-- do InnoDB. É onde ficam as entradas; rode ANALYZE TABLE antes, para o
-- número estar atualizado.
CREATE FUNCTION pi_leaf_pages(tbl VARCHAR(64), idx VARCHAR(64)) RETURNS BIGINT READS SQL DATA
    RETURN (SELECT stat_value FROM mysql.innodb_index_stats
            WHERE database_name = DATABASE() AND table_name = tbl
              AND index_name = idx AND stat_name = 'n_leaf_pages')//

-- Executa um comando de escrita e devolve quantos bytes de redo log o
-- servidor gerou enquanto ele rodava. O contador é do servidor inteiro: com
-- outras sessões escrevendo ao mesmo tempo, o número vem inflado.
CREATE PROCEDURE pi_redo(stmt TEXT, OUT redo_bytes BIGINT)
BEGIN
    DECLARE lsn_before BIGINT;
    SELECT variable_value INTO lsn_before FROM performance_schema.global_status
    WHERE variable_name = 'Innodb_redo_log_current_lsn';
    SET @pi_sql = stmt;
    PREPARE pi_stmt FROM @pi_sql;
    EXECUTE pi_stmt;
    DEALLOCATE PREPARE pi_stmt;
    SELECT variable_value - lsn_before INTO redo_bytes FROM performance_schema.global_status
    WHERE variable_name = 'Innodb_redo_log_current_lsn';
END//

-- DROP INDEX só se o índice existir, para o exemplo poder rodar de novo
-- depois de uma execução interrompida.
CREATE PROCEDURE pi_drop_index(tbl VARCHAR(64), idx VARCHAR(64))
BEGIN
    IF EXISTS (SELECT 1 FROM information_schema.statistics
               WHERE table_schema = DATABASE() AND table_name = tbl AND index_name = idx) THEN
        SET @pi_sql = CONCAT('DROP INDEX `', idx, '` ON `', tbl, '`');
        PREPARE pi_stmt FROM @pi_sql;
        EXECUTE pi_stmt;
        DEALLOCATE PREPARE pi_stmt;
    END IF;
END//

-- Idem para coluna.
CREATE PROCEDURE pi_drop_column(tbl VARCHAR(64), col VARCHAR(64))
BEGIN
    IF EXISTS (SELECT 1 FROM information_schema.columns
               WHERE table_schema = DATABASE() AND table_name = tbl AND column_name = col) THEN
        SET @pi_sql = CONCAT('ALTER TABLE `', tbl, '` DROP COLUMN `', col, '`');
        PREPARE pi_stmt FROM @pi_sql;
        EXECUTE pi_stmt;
        DEALLOCATE PREPARE pi_stmt;
    END IF;
END//

DELIMITER ;
