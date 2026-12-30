-- VACUUM · MySQL · 01: escrita em massa, purge e OPTIMIZE TABLE
--
-- O mesmo roteiro do Experimento 1 do PostgreSQL, numa cópia de 1 milhão
-- de linhas. No InnoDB a linha é alterada no lugar e a versão antiga vai
-- para o undo log, fora da tabela: UPDATE não deixa linha morta no arquivo
-- de dados. Atualizar uma coluna sem índice não faz o arquivo crescer;
-- atualizar a coluna indexada faz, por causa do índice secundário. O que
-- sobra de um DELETE vira espaço livre DENTRO do arquivo (DATA_FREE)
-- depois que o purge passa. O arquivo só diminui com OPTIMIZE TABLE, que
-- reconstrói a tabela.
--   arquivo     tamanho do .ibd no disco (INNODB_TABLESPACES.FILE_SIZE)
--   DATA_FREE   espaço livre dentro do arquivo (information_schema.TABLES)
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/vacuum/mysql/01_bulk_write_purge_optimize.sql

SET SESSION information_schema_stats_expiry = 0;  -- ler o tamanho atual, não o guardado em cache

DROP TABLE IF EXISTS grades_churn;
CREATE TABLE grades_churn LIKE grades;
INSERT INTO grades_churn SELECT * FROM grades WHERE id <= 1000000;

DROP PROCEDURE IF EXISTS vacuum_record_step;
DELIMITER //
-- Uma linha por passo. O purge trabalha em segundo plano: antes de medir, a
-- procedure espera o DATA_FREE parar de mudar (duas leituras iguais com 2 s
-- de intervalo).
CREATE PROCEDURE vacuum_record_step(step_label VARCHAR(60))
BEGIN
    DECLARE previous_free BIGINT DEFAULT -1;
    DECLARE current_free BIGINT DEFAULT -2;
    DECLARE waited INT DEFAULT 0;
    CREATE TEMPORARY TABLE IF NOT EXISTS vacuum_steps (
        step_no INT AUTO_INCREMENT PRIMARY KEY, step VARCHAR(60), row_count INT, file_mb INT, data_free_mb INT);
    WHILE previous_free <> current_free AND waited < 120 DO
        SET previous_free = current_free;
        DO SLEEP(2);
        SET waited = waited + 2;
        SELECT data_free INTO current_free FROM information_schema.tables
        WHERE table_schema = DATABASE() AND table_name = 'grades_churn';
    END WHILE;
    INSERT INTO vacuum_steps (step, row_count, file_mb, data_free_mb)
    SELECT step_label, (SELECT COUNT(*) FROM grades_churn), ROUND(s.file_size / 1024 / 1024), ROUND(t.data_free / 1024 / 1024)
    FROM information_schema.tables AS t
    JOIN information_schema.innodb_tablespaces AS s ON s.name = CONCAT(t.table_schema, '/', t.table_name)
    WHERE t.table_schema = DATABASE() AND t.table_name = 'grades_churn';
END//
DELIMITER ;

CALL vacuum_record_step('início');

-- name não tem índice: a linha muda no lugar e nada mais.
UPDATE grades_churn SET name = REVERSE(name) WHERE id <= 300000;
CALL vacuum_record_step('UPDATE de name em 300 mil linhas');

-- g tem índice: além da linha, o índice secundário ganha uma entrada nova por linha.
UPDATE grades_churn SET g = g + 1 WHERE id <= 300000;
CALL vacuum_record_step('UPDATE de g em 300 mil linhas');

UPDATE grades_churn SET g = g + 1 WHERE id > 300000 AND id <= 600000;
CALL vacuum_record_step('UPDATE de g em outras 300 mil');

DELETE FROM grades_churn WHERE id <= 500000;
CALL vacuum_record_step('DELETE de 500 mil linhas');

INSERT INTO grades_churn SELECT * FROM grades WHERE id <= 250000;
CALL vacuum_record_step('INSERT de 250 mil linhas');

SET @started = NOW(6);
OPTIMIZE TABLE grades_churn;
SELECT ROUND(TIMESTAMPDIFF(MICROSECOND, @started, NOW(6)) / 1e6, 1) AS optimize_seconds;
CALL vacuum_record_step('OPTIMIZE TABLE');

SELECT step, row_count, file_mb, data_free_mb FROM vacuum_steps ORDER BY step_no;

SELECT file_mb, data_free_mb INTO @file_start, @free_start         FROM vacuum_steps WHERE step_no = 1;
SELECT file_mb                INTO @file_name_updated              FROM vacuum_steps WHERE step_no = 2;
SELECT file_mb, data_free_mb INTO @file_updated, @free_updated     FROM vacuum_steps WHERE step_no = 4;
SELECT file_mb, data_free_mb INTO @file_deleted, @free_deleted     FROM vacuum_steps WHERE step_no = 5;
SELECT file_mb, data_free_mb INTO @file_inserted, @free_inserted   FROM vacuum_steps WHERE step_no = 6;
SELECT file_mb, data_free_mb INTO @file_optimized, @free_optimized FROM vacuum_steps WHERE step_no = 7;

SELECT perf_check(@file_name_updated = @file_start,
                  'UPDATE em coluna sem índice (30% das linhas): o arquivo não cresceu, a linha muda no lugar') AS checked;
SELECT perf_check(@file_updated > @file_start AND @file_updated < @file_start * 1.3,
                  'UPDATE da coluna indexada em 60% das linhas: o arquivo cresceu, e menos de 30%') AS checked;
SELECT perf_check(@file_deleted = @file_updated AND @free_deleted > @free_updated + 20,
                  'DELETE de metade das linhas: o arquivo não diminuiu; o espaço virou DATA_FREE') AS checked;
SELECT perf_check(@file_inserted = @file_deleted AND @free_inserted < @free_deleted,
                  'INSERT seguinte: coube no espaço livre, o arquivo não cresceu') AS checked;
SELECT perf_check(@file_optimized < @file_inserted * 0.8,
                  'OPTIMIZE TABLE reconstruiu a tabela e devolveu o espaço ao sistema operacional') AS checked;

DROP PROCEDURE vacuum_record_step;
DROP TABLE grades_churn;
