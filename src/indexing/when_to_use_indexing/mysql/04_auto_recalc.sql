-- Quando usar índice · MySQL · 04: o recálculo automático do InnoDB conserta sozinho, mas não na hora
--
-- Com innodb_stats_auto_recalc ligado (o padrão), o InnoDB refaz a
-- estatística persistente de uma tabela depois que mais de 10% das linhas
-- mudam (o limite é o da documentação do MySQL). O recálculo roda numa thread
-- em segundo plano, sem hora marcada. Logo depois de uma carga, a estatística
-- guardada pode ser a antiga (3 linhas), uma foto tirada no meio da carga ou
-- já a nova: as três coisas aconteceram em execuções diferentes deste arquivo.
--
-- O exemplo mostra o que está guardado logo depois da carga e espera até
-- existir uma estatística nova (de zero a alguns segundos).
--
-- Rodar: tools/run src/indexing/when_to_use_indexing/mysql/04_auto_recalc.sql

source src/indexing/when_to_use_indexing/mysql/_helpers.sql

DROP TABLE IF EXISTS wi_stale_auto;
CREATE TABLE wi_stale_auto (
    id INT PRIMARY KEY,
    f1 INT NOT NULL,
    KEY wi_stale_auto_f1_idx (f1)
) ENGINE = InnoDB;
INSERT INTO wi_stale_auto VALUES (1, 1), (2, 2), (3, 3);
ANALYZE TABLE wi_stale_auto;

DROP PROCEDURE IF EXISTS wi_wait_recalc;
DELIMITER //
CREATE PROCEDURE wi_wait_recalc()
BEGIN
    DECLARE started DATETIME(6) DEFAULT SYSDATE(6);
    DECLARE seen BIGINT DEFAULT 3;
    WHILE seen <= 3 DO
        IF TIMESTAMPDIFF(SECOND, started, SYSDATE(6)) > 180 THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'não confere: o recálculo automático não rodou em 180 s';
        END IF;
        DO SLEEP(0.5);
        SELECT n_rows INTO seen FROM mysql.innodb_table_stats
        WHERE database_name = 'lab' AND table_name = 'wi_stale_auto';
    END WHILE;
    SELECT seen AS n_rows_na_estatistica,
           ROUND(TIMESTAMPDIFF(MICROSECOND, started, SYSDATE(6)) / 1e6, 1) AS segundos_depois_da_carga;
END//
DELIMITER ;

SELECT '== 1. carga de 1.000.000 de linhas ==' AS '';
SET SESSION cte_max_recursion_depth = 1000000;
INSERT INTO wi_stale_auto
WITH RECURSIVE seq (g) AS (SELECT 4 UNION ALL SELECT g + 1 FROM seq WHERE g < 1000000)
SELECT g, g % 1000 FROM seq;
SELECT n_rows AS n_rows_logo_depois_da_carga, 1000000 AS linhas_reais FROM mysql.innodb_table_stats
WHERE database_name = 'lab' AND table_name = 'wi_stale_auto';

SELECT '== 2. esperando o recálculo automático (ninguém roda ANALYZE TABLE) ==' AS '';
CALL wi_wait_recalc();
CALL wi_check((SELECT n_rows FROM mysql.innodb_table_stats
               WHERE database_name = 'lab' AND table_name = 'wi_stale_auto') > 3,
              'a estatística persistente foi refeita sem ANALYZE TABLE manual');
DROP PROCEDURE wi_wait_recalc;
