-- Paginação · MySQL · 00: a tabela posts, com 1 milhão de linhas
--
-- posts (id, author_id, title, body, created_at), com chave primária em id
-- e um índice em (created_at, id). Três posts dividem cada created_at, de
-- propósito: é o que o exemplo 04 precisa para mostrar o desempate. São as
-- mesmas linhas de postgresql/00_setup.sql.
--
-- A carga leva em torno de meio minuto. Se a tabela já está inteira, nada
-- é recarregado.
--
-- Rodar: tools/run src/performance/pagination/mysql/00_setup.sql

DROP FUNCTION IF EXISTS perf_check;
DROP PROCEDURE IF EXISTS perf_measure;
DROP PROCEDURE IF EXISTS perf_load_posts;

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

-- Procedure de medição usada pelos exemplos seguintes. Roda a query de uma
-- página 3 vezes e guarda, em perf_measurements (tabela temporária da
-- sessão), as leituras de índice e o tempo de cada execução. A query roda
-- dentro de SELECT COUNT(*) FROM (...) para o servidor fazer todo o
-- trabalho da página sem despejar as linhas na saída.
CREATE PROCEDURE perf_measure(page_label VARCHAR(60), page_query TEXT)
BEGIN
    DECLARE attempt INT DEFAULT 1;
    DECLARE reads_a BIGINT;
    DECLARE reads_b BIGINT;
    DECLARE reads_c BIGINT;
    DECLARE started DATETIME(6);
    DECLARE elapsed_ms DECIMAL(12, 3);
    CREATE TEMPORARY TABLE IF NOT EXISTS perf_measurements (
        seq INT AUTO_INCREMENT PRIMARY KEY, label VARCHAR(60), rows_read BIGINT, ms DECIMAL(12, 3));
    SET @perf_sql = CONCAT('SELECT COUNT(*) INTO @perf_rows FROM (', page_query, ') AS page');
    PREPARE perf_stmt FROM @perf_sql;
    WHILE attempt <= 3 DO
        -- Handler_read_*: entradas de índice que o InnoDB leu (por chave, a
        -- seguinte, a anterior...). Consultar os contadores também conta
        -- leituras: as duas primeiras consultas medem esse custo (b - a),
        -- que sai da conta no fim.
        SELECT SUM(variable_value) INTO reads_a FROM performance_schema.session_status
        WHERE variable_name IN ('Handler_read_first', 'Handler_read_key', 'Handler_read_last',
                                'Handler_read_next', 'Handler_read_prev');
        SELECT SUM(variable_value) INTO reads_b FROM performance_schema.session_status
        WHERE variable_name IN ('Handler_read_first', 'Handler_read_key', 'Handler_read_last',
                                'Handler_read_next', 'Handler_read_prev');
        SET started = SYSDATE(6);
        EXECUTE perf_stmt;
        SET elapsed_ms = TIMESTAMPDIFF(MICROSECOND, started, SYSDATE(6)) / 1000;
        SELECT SUM(variable_value) INTO reads_c FROM performance_schema.session_status
        WHERE variable_name IN ('Handler_read_first', 'Handler_read_key', 'Handler_read_last',
                                'Handler_read_next', 'Handler_read_prev');
        INSERT INTO perf_measurements (label, rows_read, ms)
        VALUES (page_label, (reads_c - reads_b) - (reads_b - reads_a), elapsed_ms);
        SET attempt = attempt + 1;
    END WHILE;
    DEALLOCATE PREPARE perf_stmt;
END//

CREATE PROCEDURE perf_load_posts()
BEGIN
    DECLARE same_shape BOOLEAN DEFAULT FALSE;
    DECLARE intact     BOOLEAN DEFAULT FALSE;

    -- A tabela já existe com as colunas e os índices esperados?
    SELECT (SELECT GROUP_CONCAT(CONCAT(column_name, ' ', column_type) ORDER BY ordinal_position SEPARATOR ', ')
            FROM information_schema.columns
            WHERE table_schema = DATABASE() AND table_name = 'posts')
               = 'id bigint, author_id int, title varchar(40), body varchar(128), created_at datetime'
       AND (SELECT GROUP_CONCAT(CONCAT(index_name, '.', column_name) ORDER BY index_name, seq_in_index SEPARATOR ', ')
            FROM information_schema.statistics
            WHERE table_schema = DATABASE() AND table_name = 'posts')
               = 'posts_created_at_id_idx.created_at, posts_created_at_id_idx.id, PRIMARY.id'
    INTO same_shape;

    -- E com as mesmas linhas? 500000500000 é a soma dos ids de 1 a 1 milhão.
    IF same_shape THEN
        SELECT COUNT(*) = 1000000 AND SUM(id) = 500000500000 AND SUM(author_id) = 498574650 INTO intact FROM posts;
    END IF;

    IF intact THEN
        SELECT 'posts já está carregada: nada a recarregar' AS setup;
    ELSE
        SELECT 'carregando posts: 1 milhão de linhas' AS setup;
        DROP TABLE IF EXISTS posts;
        CREATE TABLE posts (
            id         BIGINT       NOT NULL PRIMARY KEY,
            author_id  INT          NOT NULL,
            title      VARCHAR(40)  NOT NULL,
            body       VARCHAR(128) NOT NULL,
            created_at DATETIME     NOT NULL
        ) ENGINE = InnoDB;
        SET SESSION cte_max_recursion_depth = 1000000;
        INSERT INTO posts (id, author_id, title, body, created_at)
        WITH RECURSIVE seq (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM seq WHERE i < 1000000)
        SELECT i,
               1 + CONV(LEFT(MD5(i), 4), 16, 10) % 1000,                      -- 1000 autores
               CONCAT('Post ', i),
               REPEAT(MD5(i), 4),                                             -- 128 caracteres
               TIMESTAMP('2026-01-01 00:00:00') + INTERVAL (i DIV 3) MINUTE   -- 3 posts por minuto
        FROM seq;
        ALTER TABLE posts ADD INDEX posts_created_at_id_idx (created_at, id);
    END IF;
END//

DELIMITER ;

CALL perf_load_posts();
DROP PROCEDURE perf_load_posts;

ANALYZE TABLE posts;

SELECT COUNT(*) AS `rows`, MIN(id) AS first_id, MAX(id) AS last_id FROM posts;
SELECT ROUND(data_length / 1024 / 1024)  AS data_mb,
       ROUND(index_length / 1024 / 1024) AS index_mb
FROM information_schema.tables
WHERE table_schema = DATABASE() AND table_name = 'posts';
SELECT id, author_id, title, LEFT(body, 16) AS body_start, created_at FROM posts WHERE id <= 5 ORDER BY id;
