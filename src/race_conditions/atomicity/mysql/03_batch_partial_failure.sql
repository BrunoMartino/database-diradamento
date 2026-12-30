-- Atomicidade · MySQL · 03: lote com falha parcial
--
-- Dados que não são estoque, carga, dinheiro nem documento fiscal podem
-- entrar em lote, onde a falha de um item não mata o lote. A regra: cada
-- item tem até 3 tentativas; se as 3 falham, o erro vai para um log e o
-- lote segue para o próximo item; no fim a resposta traz o total, os
-- sucessos, as falhas e o log de cada falha.
--
-- No MySQL o erro desfaz só o comando que falhou (exemplo 02), então o
-- lote não morre sozinho. O risco é o inverso do PostgreSQL: o item ficar
-- pela metade. Cada item aqui são dois INSERTs (o contato e a etiqueta
-- dele); se o segundo falha, o primeiro já entrou. Por isso cada tentativa
-- começa com um SAVEPOINT e, no erro, volta a ele.
--
-- O lote de exemplo tem 6 itens:
--   1, 3, 6  entram na primeira tentativa
--   2        e-mail repetido: falha nas 3 tentativas (1062)
--   4        etiqueta inválida: o contato entra, a etiqueta falha (3819), o contato é desfeito
--   5        falha transitória simulada nas 2 primeiras tentativas, entra na terceira
--
-- Rodar: tools/run src/race_conditions/atomicity/mysql/03_batch_partial_failure.sql

-- @setup
DROP TABLE IF EXISTS contact_tags;
DROP TABLE IF EXISTS contacts;
DROP TABLE IF EXISTS contact_import_items;
DROP TABLE IF EXISTS contact_import_errors;
CREATE TABLE contacts (
    email VARCHAR(100) PRIMARY KEY,
    name  VARCHAR(100) NOT NULL
) ENGINE = InnoDB;
CREATE TABLE contact_tags (
    email VARCHAR(100) NOT NULL,
    tag   VARCHAR(20)  NOT NULL,
    PRIMARY KEY (email, tag),
    CONSTRAINT contact_tags_contact FOREIGN KEY (email) REFERENCES contacts (email),
    CONSTRAINT contact_tags_known CHECK (tag IN ('lead', 'customer', 'partner'))
) ENGINE = InnoDB;
CREATE TABLE contact_import_items (
    batch_id   INT NOT NULL,
    position   INT NOT NULL,
    email      VARCHAR(100) NOT NULL,
    name       VARCHAR(100) NOT NULL,
    tag        VARCHAR(20)  NOT NULL,
    fail_first INT NOT NULL DEFAULT 0,
    PRIMARY KEY (batch_id, position)
) ENGINE = InnoDB;
CREATE TABLE contact_import_errors (
    batch_id INT NOT NULL,
    position INT NOT NULL,
    attempts INT NOT NULL,
    errno    INT NOT NULL,
    message  VARCHAR(255) NOT NULL
) ENGINE = InnoDB;
INSERT INTO contact_import_items (batch_id, position, email, name, tag, fail_first) VALUES
    (1, 1, 'ana@example.com',  'Ana',   'lead',     0),
    (1, 2, 'ana@example.com',  'Ana 2', 'lead',     0),
    (1, 3, 'bia@example.com',  'Bia',   'customer', 0),
    (1, 4, 'caio@example.com', 'Caio',  'vip',      0),
    (1, 5, 'dani@example.com', 'Dani',  'partner',  2),
    (1, 6, 'edu@example.com',  'Edu',   'lead',     0);
DROP PROCEDURE IF EXISTS run_contact_import_naive;
DROP PROCEDURE IF EXISTS run_contact_import;

-- O lote ingênuo: ignora o erro e segue, sem savepoint.
-- @setup [bloco]
CREATE PROCEDURE run_contact_import_naive(IN p_batch INT)
BEGIN
    DECLARE v_position INT DEFAULT 0;
    DECLARE v_total    INT;
    DECLARE CONTINUE HANDLER FOR SQLEXCEPTION BEGIN END;  -- engole o erro e vai para o próximo comando
    SELECT count(*) INTO v_total FROM contact_import_items WHERE batch_id = p_batch;
    START TRANSACTION;
    WHILE v_position < v_total DO
        SET v_position = v_position + 1;
        INSERT INTO contacts (email, name)
            SELECT email, name FROM contact_import_items WHERE batch_id = p_batch AND position = v_position;
        INSERT INTO contact_tags (email, tag)
            SELECT email, tag FROM contact_import_items WHERE batch_id = p_batch AND position = v_position;
    END WHILE;
    COMMIT;
END

-- @app
CALL run_contact_import_naive(1);

-- @check [valor 1]  o item 4 ficou pela metade: o contato de caio entrou...
SELECT count(*) FROM contacts WHERE email = 'caio@example.com';

-- @check [valor 0]  ...sem a etiqueta, que falhou. E ninguém ficou sabendo
SELECT count(*) FROM contact_tags WHERE email = 'caio@example.com';

-- O lote com falha parcial.
-- @setup
DELETE FROM contact_tags;
DELETE FROM contacts;

-- @setup [bloco]
CREATE PROCEDURE run_contact_import(IN p_batch INT)
BEGIN
    DECLARE v_position   INT DEFAULT 0;
    DECLARE v_total      INT;
    DECLARE v_succeeded  INT DEFAULT 0;
    DECLARE v_failed     INT DEFAULT 0;
    DECLARE v_attempt    INT;
    DECLARE v_done       INT;
    DECLARE v_fail_first INT;
    DECLARE v_errno      INT;
    DECLARE v_message    VARCHAR(255);
    SELECT count(*) INTO v_total FROM contact_import_items WHERE batch_id = p_batch;
    START TRANSACTION;
    WHILE v_position < v_total DO
        SET v_position = v_position + 1;
        SET v_attempt = 0;
        SET v_done = 0;
        SELECT fail_first INTO v_fail_first FROM contact_import_items WHERE batch_id = p_batch AND position = v_position;
        WHILE v_done = 0 AND v_attempt < 3 DO
            SET v_attempt = v_attempt + 1;
            SAVEPOINT item_attempt;
            BEGIN
                -- em qualquer erro: guarda o erro, desfaz o que a tentativa gravou e sai do bloco
                DECLARE EXIT HANDLER FOR SQLEXCEPTION
                BEGIN
                    GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, v_message = MESSAGE_TEXT;
                    ROLLBACK TO SAVEPOINT item_attempt;
                END;
                IF v_attempt <= v_fail_first THEN
                    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'falha transitória simulada';
                END IF;
                INSERT INTO contacts (email, name)
                    SELECT email, name FROM contact_import_items WHERE batch_id = p_batch AND position = v_position;
                INSERT INTO contact_tags (email, tag)
                    SELECT email, tag FROM contact_import_items WHERE batch_id = p_batch AND position = v_position;
                SET v_done = 1;
            END;
        END WHILE;
        IF v_done = 1 THEN
            SET v_succeeded = v_succeeded + 1;
        ELSE
            SET v_failed = v_failed + 1;
            INSERT INTO contact_import_errors VALUES (p_batch, v_position, v_attempt, v_errno, v_message);
        END IF;
    END WHILE;
    COMMIT;
    SELECT v_total AS total, v_succeeded AS succeeded, v_failed AS failed;
END

-- @app [valor 6]  a resposta do lote: total, sucessos e falhas
CALL run_contact_import(1);

-- @app [linhas 2]  e o log de cada falha: item, tentativas e o último erro
SELECT position, attempts, errno, message FROM contact_import_errors WHERE batch_id = 1 ORDER BY position;

-- @check [valor 4]  entraram os itens 1, 3, 5 e 6
SELECT count(*) FROM contacts;

-- @check [valor 3]  os dois itens que falharam gastaram as 3 tentativas
SELECT min(attempts) FROM contact_import_errors WHERE batch_id = 1;

-- @check [valor 0]  o item 4 é tudo-ou-nada: a etiqueta falhou, o contato dele foi desfeito
SELECT count(*) FROM contacts WHERE email = 'caio@example.com';

-- @check [valor 1]  o item 5 entrou na terceira tentativa, completo
SELECT count(*) FROM contact_tags WHERE email = 'dani@example.com';
