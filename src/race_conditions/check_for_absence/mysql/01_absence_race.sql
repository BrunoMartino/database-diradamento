-- Verificar ausência antes de criar · MySQL · 01: a corrida
--
-- "Já existe reserva para esta sala neste dia? Se não, INSERT." As duas
-- requisições consultam, as duas veem zero linhas e as duas inserem. Estar
-- dentro de uma transação REPEATABLE READ não muda nada: não há linha
-- para disputar.
--
-- Rodar: tools/run src/race_conditions/check_for_absence/mysql/01_absence_race.sql

-- @setup
DROP TABLE IF EXISTS bookings;
CREATE TABLE bookings (
    id      BIGINT AUTO_INCREMENT PRIMARY KEY,
    room_id INT NOT NULL,
    day     DATE NOT NULL,
    guest   VARCHAR(50) NOT NULL,
    KEY bookings_room_day (room_id, day)
) ENGINE = InnoDB;

-- @A [valor 0]  A verifica: ninguém reservou
START TRANSACTION;
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- @B [valor 0]  B verifica: ninguém reservou
START TRANSACTION;
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- @A [linhas 1]
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'ana');

-- @B [linhas 1]  o INSERT de B não espera o de A: são linhas diferentes
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'bia');

-- @A
COMMIT;

-- @B
COMMIT;

-- @check [valor 2]  duas reservas para a mesma sala no mesmo dia
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- 20 requisições de uma vez. A procedure faz o papel da aplicação:
-- verifica, "pensa" 50 ms e insere, tudo numa transação.
-- @setup
TRUNCATE bookings;
DROP PROCEDURE IF EXISTS book_room_naive;

-- @setup [bloco]
CREATE PROCEDURE book_room_naive(IN p_room INT, IN p_day DATE, IN p_guest VARCHAR(50))
BEGIN
    DECLARE v_count INT;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    SELECT count(*) INTO v_count FROM bookings WHERE room_id = p_room AND day = p_day;
    IF v_count > 0 THEN
        ROLLBACK;
        SELECT 'taken' AS result;
    ELSE
        DO SLEEP(0.05);  -- a aplicação trabalhando entre verificar e criar
        INSERT INTO bookings (room_id, day, guest) VALUES (p_room, p_day, p_guest);
        COMMIT;
        SELECT 'booked' AS result;
    END IF;
END

-- @paralelo 20 [conta booked >1]  uma sala, um dia, várias reservas
CALL book_room_naive(1, '2027-01-10', 'guest');

-- @check [valor >1]
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';
