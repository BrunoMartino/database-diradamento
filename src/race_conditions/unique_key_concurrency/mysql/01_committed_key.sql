-- Chave única e concorrência · MySQL · 01: chave já commitada
--
-- Uma conexão insere o id 1 fora de transação, com sucesso imediato. A
-- segunda conexão tenta o mesmo id e recebe o erro de chave duplicada na
-- hora (errno 1062, SQLSTATE 23000), sem esperar nada: é forçada a tentar
-- de novo com outro id. Com 20 conexões no mesmo instante disputando o
-- mesmo id, uma vence e 19 recebem o erro. No fim, a procedure
-- claim_next_ticket faz o papel da aplicação que trata o erro com retry:
-- 20 clientes, 20 ids diferentes, nenhum duplicado.
--
-- Rodar: tools/run src/race_conditions/unique_key_concurrency/mysql/01_committed_key.sql

-- @setup
DROP TABLE IF EXISTS tickets;
CREATE TABLE tickets (
    id    INT PRIMARY KEY,
    owner VARCHAR(50) NOT NULL
) ENGINE = InnoDB;

-- @A [linhas 1]  A insere o id 1 fora de transação: sucesso imediato
INSERT INTO tickets (id, owner) VALUES (1, 'ana');

-- @B [erro 1062]  B tenta o mesmo id: chave duplicada, na hora
INSERT INTO tickets (id, owner) VALUES (1, 'bia');

-- @B [linhas 1]  o erro é tratável: B repete com o próximo id
INSERT INTO tickets (id, owner) VALUES (2, 'bia');

-- A mesma disputa com 20 conexões no mesmo instante, todas pelo id 3.
-- @paralelo 20 [ok 1, erro 1062]  um vencedor, 19 erros de chave duplicada
INSERT INTO tickets (id, owner) VALUES (3, 'cliente');

-- @check [valor 1]  o id 3 existe uma vez só
SELECT count(*) FROM tickets WHERE id = 3;

-- O retry do lado de quem perde. A procedure faz o papel da aplicação:
-- calcula o próximo id livre, "pensa" 10 ms, tenta inserir e, se a chave
-- já foi tomada nesse intervalo (erro 1062), calcula de novo.
-- @setup
DROP TABLE IF EXISTS ticket_attempts;
CREATE TABLE ticket_attempts (ticket_id INT NOT NULL, attempts INT NOT NULL) ENGINE = InnoDB;
DROP PROCEDURE IF EXISTS claim_next_ticket;

-- @setup [bloco]
CREATE PROCEDURE claim_next_ticket(IN p_owner VARCHAR(50))
BEGIN
    DECLARE v_id       INT;
    DECLARE v_attempts INT DEFAULT 0;
    DECLARE v_inserted INT DEFAULT 0;
    -- chave duplicada: alguém pegou esse id primeiro, volta e calcula de novo
    DECLARE CONTINUE HANDLER FOR 1062 SET v_inserted = 0;
    WHILE v_inserted = 0 DO
        SET v_attempts = v_attempts + 1;
        SELECT COALESCE(MAX(id), 0) + 1 INTO v_id FROM tickets;
        DO SLEEP(0.01);  -- a aplicação trabalhando entre calcular e inserir
        SET v_inserted = 1;
        INSERT INTO tickets (id, owner) VALUES (v_id, p_owner);
    END WHILE;
    INSERT INTO ticket_attempts VALUES (v_id, v_attempts);
    SELECT v_id AS ticket_id;
END

-- @paralelo 20 [ok 20]  todos calculam o mesmo "próximo id"; a chave única decide quem fica com ele
CALL claim_next_ticket('cliente');

-- @check [valor 20]  20 clientes, 20 ids diferentes
SELECT count(DISTINCT ticket_id) FROM ticket_attempts;

-- @check [valor >20]  quem perdeu a disputa repetiu: mais tentativas do que clientes
SELECT sum(attempts) FROM ticket_attempts;
