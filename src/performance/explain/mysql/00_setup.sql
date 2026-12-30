-- EXPLAIN · MySQL · 00: a tabela grades, com 10 milhões de linhas
--
-- grades (id, g = nota de 0 a 100, name = nome do aluno), com chave
-- primária em id, índice secundário em g e SEM índice em name. São as
-- mesmas 10 milhões de linhas de postgresql/00_setup.sql: nota e nome saem
-- do md5 do id. É a tabela dos exemplos de explain, explain_analyze e vacuum.
--
-- A carga leva em torno de dois minutos. Se a tabela já está inteira
-- (mesmas colunas, mesmos índices, mesmas linhas), nada é recarregado.
--
-- Rodar: tools/run src/performance/explain/mysql/00_setup.sql

DROP FUNCTION IF EXISTS perf_check;
DROP PROCEDURE IF EXISTS perf_load_grades;

DELIMITER //

-- Função de conferência usada pelos exemplos seguintes: falha o arquivo
-- quando a condição não é verdadeira.
CREATE FUNCTION perf_check(ok BOOLEAN, message VARCHAR(110)) RETURNS VARCHAR(128) DETERMINISTIC
BEGIN
    IF ok IS NOT TRUE THEN
        SET message = CONCAT('não confere: ', message);
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = message;
    END IF;
    RETURN CONCAT('✔ ', message);
END//

CREATE PROCEDURE perf_load_grades()
BEGIN
    DECLARE same_shape BOOLEAN DEFAULT FALSE;
    DECLARE intact     BOOLEAN DEFAULT FALSE;

    -- A tabela já existe com as colunas e os índices esperados?
    SELECT (SELECT GROUP_CONCAT(CONCAT(column_name, ' ', column_type) ORDER BY ordinal_position SEPARATOR ', ')
            FROM information_schema.columns
            WHERE table_schema = DATABASE() AND table_name = 'grades')
               = 'id int, g double, name varchar(32)'
       AND (SELECT GROUP_CONCAT(CONCAT(index_name, '(', column_name, ')') ORDER BY index_name SEPARATOR ', ')
            FROM information_schema.statistics
            WHERE table_schema = DATABASE() AND table_name = 'grades')
               = 'grades_g_idx(g), PRIMARY(id)'
    INTO same_shape;

    -- E com as mesmas linhas? 499859859 é a soma das notas que a carga gera.
    IF same_shape THEN
        SELECT COUNT(*) = 10000000 AND SUM(g) = 499859859 INTO intact FROM grades;
    END IF;

    IF intact THEN
        SELECT 'grades já está carregada: nada a recarregar' AS setup;
    ELSE
        SELECT 'carregando grades: 10 milhões de linhas' AS setup;
        DROP TABLE IF EXISTS grades;
        CREATE TABLE grades (
            id   INT         NOT NULL PRIMARY KEY,
            g    DOUBLE      NOT NULL,
            name VARCHAR(32) NOT NULL
        ) ENGINE = InnoDB;
        SET SESSION cte_max_recursion_depth = 10000000;
        INSERT INTO grades (id, g, name)
        WITH RECURSIVE seq (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM seq WHERE i < 10000000)
        SELECT i,
               ROUND(CONV(SUBSTR(MD5(i), 25, 8), 16, 10) / POW(2, 32) * 100),  -- nota de 0 a 100
               LEFT(MD5(i), 18)                                                -- 18 caracteres hexadecimais
        FROM seq;
        -- O índice secundário entra depois da carga: construir de uma vez é
        -- mais rápido do que manter o índice a cada linha inserida.
        ALTER TABLE grades ADD INDEX grades_g_idx (g);
    END IF;
END//

DELIMITER ;

CALL perf_load_grades();
DROP PROCEDURE perf_load_grades;

-- Estatísticas em dia: é delas que saem rows e filtered do EXPLAIN.
ANALYZE TABLE grades;

SELECT COUNT(*) AS `rows`, MIN(id) AS first_id, MAX(id) AS last_id FROM grades;
SELECT ROUND(data_length / 1024 / 1024)  AS data_mb,
       ROUND(index_length / 1024 / 1024) AS index_mb
FROM information_schema.tables
WHERE table_schema = DATABASE() AND table_name = 'grades';
SELECT * FROM grades WHERE id IN (1, 2, 5000000) ORDER BY id;
