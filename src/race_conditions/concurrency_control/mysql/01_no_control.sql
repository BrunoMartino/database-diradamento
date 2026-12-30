-- Controle de concorrência · MySQL · 01: sem controle nenhum
--
-- Duas requisições leem o assento como livre, as duas decidem reservar e as
-- duas gravam. O banco aceita as duas escritas: a segunda sobrescreve a
-- primeira (lost update) e os dois clientes recebem "reservado". O
-- REPEATABLE READ padrão do InnoDB não muda nada: SELECT comum não trava.
--
-- Rodar: tools/run src/race_conditions/concurrency_control/mysql/01_no_control.sql

-- @setup
DROP TABLE IF EXISTS seats;
CREATE TABLE seats (
    id        INT PRIMARY KEY,
    status    VARCHAR(20) NOT NULL DEFAULT 'free',
    booked_by VARCHAR(50),
    version   INT NOT NULL DEFAULT 1
) ENGINE = InnoDB;
INSERT INTO seats (id) VALUES (42);

-- @A [valor free]  A lê: assento livre
START TRANSACTION;
SELECT status FROM seats WHERE id = 42;

-- @B [valor free]  B lê o mesmo estado, antes de A gravar
START TRANSACTION;
SELECT status FROM seats WHERE id = 42;

-- @A [linhas 1]  a aplicação de A decidiu com o que leu: reserva
UPDATE seats SET status = 'booked', booked_by = 'ana' WHERE id = 42;

-- @A
COMMIT;

-- @B [linhas 1]  a aplicação de B decidiu com um valor que já não vale: reserva também
UPDATE seats SET status = 'booked', booked_by = 'bia' WHERE id = 42;

-- @B
COMMIT;

-- @check [valor bia]  ana recebeu "reservado", mas o assento é de bia
SELECT booked_by FROM seats WHERE id = 42;

-- A mesma corrida com 20 clientes de uma vez. A procedure faz o papel da
-- aplicação: lê, "pensa" 50 ms e grava.
-- @setup
UPDATE seats SET status = 'free', booked_by = NULL WHERE id = 42;
DROP PROCEDURE IF EXISTS book_seat_naive;

-- @setup [bloco]
CREATE PROCEDURE book_seat_naive(IN p_seat INT, IN p_customer VARCHAR(50))
BEGIN
    DECLARE v_status VARCHAR(20);
    START TRANSACTION;
    SELECT status INTO v_status FROM seats WHERE id = p_seat;
    IF v_status <> 'free' THEN
        ROLLBACK;
        SELECT 'taken' AS result;
    ELSE
        DO SLEEP(0.05);  -- a aplicação trabalhando entre ler e gravar
        UPDATE seats SET status = 'booked', booked_by = p_customer WHERE id = p_seat;
        COMMIT;
        SELECT 'booked' AS result;
    END IF;
END

-- @paralelo 20 [conta booked >1]  um assento, vários "reservado"
CALL book_seat_naive(42, 'cliente');
