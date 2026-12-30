-- Índices parciais · MySQL · 03: efeito nas escritas das alternativas
--
-- Três tabelas iguais, que só diferem no índice: nenhum, índice sobre a
-- coluna gerada que vale NULL fora da condição (a alternativa mais próxima
-- do índice parcial) e índice comum em (status). As mesmas escritas rodam
-- nas três. Prova que, ao contrário do índice parcial do PostgreSQL, a
-- linha fora da condição entra no índice (com chave NULL) e que o update
-- que tira a linha da condição troca a entrada de lugar na hora.
-- O redo log gerado aparece como informação; a conferência usa só as
-- entradas e as páginas do índice.
--
-- Rodar: tools/run src/indexing/partial_indexes/mysql/03_write_effects.sql

source src/indexing/partial_indexes/mysql/_helpers.sql

DROP TABLE IF EXISTS pi_w_none, pi_w_flag, pi_w_full, pi_w_log;
CREATE TABLE pi_w_none (
    id          INT           PRIMARY KEY,
    customer_id INT           NOT NULL,
    status      VARCHAR(20)   NOT NULL,
    total       DECIMAL(10,2) NOT NULL,
    created_at  DATETIME      NOT NULL
) ENGINE = InnoDB;
CREATE TABLE pi_w_flag LIKE pi_w_none;
CREATE TABLE pi_w_full LIKE pi_w_none;

ALTER TABLE pi_w_flag
    ADD COLUMN active_flag TINYINT AS (IF(status = 'active', 1, NULL)) VIRTUAL,
    ADD INDEX pi_w_flag_active (active_flag);
ALTER TABLE pi_w_full ADD INDEX pi_w_full_status (status);

CREATE TABLE pi_w_log (step INT, index_on_status VARCHAR(20), redo_bytes BIGINT);

-- As linhas de cada passo, iguais para as três tabelas.
SET SESSION cte_max_recursion_depth = 200000;
SET @cols    = ' (id, customer_id, status, total, created_at) ';
SET @outside = 'WITH RECURSIVE seq (g) AS (SELECT 1 UNION ALL SELECT g + 1 FROM seq WHERE g < 100000)
                SELECT g, g % 20000 + 1, ''completed'', 10, NOW() FROM seq';
SET @inside  = 'WITH RECURSIVE seq (g) AS (SELECT 100001 UNION ALL SELECT g + 1 FROM seq WHERE g < 200000)
                SELECT g, g % 20000 + 1, ''active'', 10, NOW() FROM seq';
SET @leave   = ' SET status = ''completed'' WHERE id BETWEEN 100001 AND 150000';

SELECT '== 1. Insert FORA da condição: 100.000 pedidos que já entram concluídos ==' AS '';
CALL pi_redo(CONCAT('INSERT INTO pi_w_none', @cols, @outside), @redo);
INSERT INTO pi_w_log VALUES (1, 'nenhum', @redo);
CALL pi_redo(CONCAT('INSERT INTO pi_w_flag', @cols, @outside), @redo);
INSERT INTO pi_w_log VALUES (1, 'coluna gerada', @redo);
CALL pi_redo(CONCAT('INSERT INTO pi_w_full', @cols, @outside), @redo);
INSERT INTO pi_w_log VALUES (1, '(status)', @redo);
SELECT index_on_status, ROUND(redo_bytes / 1024 / 1024, 1) AS redo_mb FROM pi_w_log WHERE step = 1;

ANALYZE TABLE pi_w_flag;
SELECT (SELECT COUNT(*) FROM pi_w_flag FORCE INDEX (pi_w_flag_active) WHERE active_flag IS NULL) AS null_entries,
       (SELECT COUNT(*) FROM pi_w_flag FORCE INDEX (pi_w_flag_active) WHERE active_flag = 1)     AS active_entries,
       pi_leaf_pages('pi_w_flag', 'pi_w_flag_active')                                            AS leaf_pages;
CALL pi_check((SELECT COUNT(*) FROM pi_w_flag FORCE INDEX (pi_w_flag_active) WHERE active_flag IS NULL) = 100000,
              'as 100.000 linhas fora da condição entraram no índice, com chave NULL');
CALL pi_check(pi_leaf_pages('pi_w_flag', 'pi_w_flag_active') > 20,
              'e o índice já ocupa dezenas de páginas sem guardar nenhum pedido ativo');

SELECT '== 2. Insert DENTRO da condição: 100.000 pedidos que nascem ativos ==' AS '';
CALL pi_redo(CONCAT('INSERT INTO pi_w_none', @cols, @inside), @redo);
INSERT INTO pi_w_log VALUES (2, 'nenhum', @redo);
CALL pi_redo(CONCAT('INSERT INTO pi_w_flag', @cols, @inside), @redo);
INSERT INTO pi_w_log VALUES (2, 'coluna gerada', @redo);
CALL pi_redo(CONCAT('INSERT INTO pi_w_full', @cols, @inside), @redo);
INSERT INTO pi_w_log VALUES (2, '(status)', @redo);
SELECT index_on_status, ROUND(redo_bytes / 1024 / 1024, 1) AS redo_mb FROM pi_w_log WHERE step = 2;
CALL pi_check((SELECT COUNT(*) FROM pi_w_flag FORCE INDEX (pi_w_flag_active) WHERE active_flag = 1) = 100000,
              'as 100.000 linhas ativas entraram no índice, com chave 1');

SELECT '== 3. Update que tira a linha da condição: 50.000 ativos viram concluídos ==' AS '';
CALL pi_redo(CONCAT('UPDATE pi_w_none', @leave), @redo);
INSERT INTO pi_w_log VALUES (3, 'nenhum', @redo);
CALL pi_redo(CONCAT('UPDATE pi_w_flag', @leave), @redo);
INSERT INTO pi_w_log VALUES (3, 'coluna gerada', @redo);
CALL pi_redo(CONCAT('UPDATE pi_w_full', @leave), @redo);
INSERT INTO pi_w_log VALUES (3, '(status)', @redo);
SELECT index_on_status, ROUND(redo_bytes / 1024 / 1024, 1) AS redo_mb FROM pi_w_log WHERE step = 3;

SELECT (SELECT COUNT(*) FROM pi_w_flag FORCE INDEX (pi_w_flag_active) WHERE active_flag IS NULL) AS null_entries,
       (SELECT COUNT(*) FROM pi_w_flag FORCE INDEX (pi_w_flag_active) WHERE active_flag = 1)     AS active_entries;
CALL pi_check((SELECT COUNT(*) FROM pi_w_flag FORCE INDEX (pi_w_flag_active) WHERE active_flag = 1) = 50000
              AND (SELECT COUNT(*) FROM pi_w_flag FORCE INDEX (pi_w_flag_active) WHERE active_flag IS NULL) = 150000,
              'as 50.000 entradas saíram da chave 1 e foram para a chave NULL: o índice continua com 200.000');

DROP TABLE pi_w_none, pi_w_flag, pi_w_full, pi_w_log;
