-- Controle de concorrência · MySQL · 02: lock pessimista
--
-- SELECT ... FOR UPDATE trava a linha antes de decidir. Quem chega depois
-- espera, acorda quando o primeiro termina e relê o valor já gravado.
--
-- Rodar: tools/run src/race_conditions/concurrency_control/mysql/02_pessimistic_lock.sql

-- @setup
DROP TABLE IF EXISTS seats;
CREATE TABLE seats (
    id        INT PRIMARY KEY,
    status    VARCHAR(20) NOT NULL DEFAULT 'free',
    booked_by VARCHAR(50),
    version   INT NOT NULL DEFAULT 1
) ENGINE = InnoDB;
INSERT INTO seats (id) VALUES (42);

-- @A [valor free]  A trava a linha e lê
START TRANSACTION;
SELECT status FROM seats WHERE id = 42 FOR UPDATE;

-- @B [bloqueia, depois valor booked]  B pede a mesma linha: fica na fila
START TRANSACTION;
SELECT status FROM seats WHERE id = 42 FOR UPDATE;

-- @A [linhas 1]  A decide com o valor travado
UPDATE seats SET status = 'booked', booked_by = 'ana' WHERE id = 42;

-- @A  o COMMIT libera o lock; B acorda e lê 'booked'
COMMIT;

-- @B  a aplicação de B vê o assento ocupado: desiste e responde 409
ROLLBACK;

-- @check [valor ana]
SELECT booked_by FROM seats WHERE id = 42;

-- Os mesmos 20 clientes do exemplo 01, agora travando antes de decidir.
-- @setup
UPDATE seats SET status = 'free', booked_by = NULL WHERE id = 42;
DROP PROCEDURE IF EXISTS book_seat_locked;

-- @setup [bloco]
CREATE PROCEDURE book_seat_locked(IN p_seat INT, IN p_customer VARCHAR(50))
BEGIN
    DECLARE v_status VARCHAR(20);
    START TRANSACTION;
    SELECT status INTO v_status FROM seats WHERE id = p_seat FOR UPDATE;
    IF v_status <> 'free' THEN
        ROLLBACK;
        SELECT 'taken' AS result;
    ELSE
        DO SLEEP(0.05);  -- a aplicação trabalhando com a linha travada
        UPDATE seats SET status = 'booked', booked_by = p_customer WHERE id = p_seat;
        COMMIT;
        SELECT 'booked' AS result;
    END IF;
END

-- @paralelo 20 [conta booked 1, conta taken 19]  um assento, um "reservado"
CALL book_seat_locked(42, 'cliente');
