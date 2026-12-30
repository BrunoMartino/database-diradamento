-- Verificar ausência antes de criar · MySQL · 06: SERIALIZABLE trava, não detecta
--
-- No PostgreSQL, SERIALIZABLE deixa as duas avançarem e aborta uma com
-- 40001 (ver postgresql/06). No InnoDB, SERIALIZABLE transforma a
-- verificação em SELECT ... FOR SHARE: as duas leituras deixam um lock
-- compartilhado no intervalo onde a reserva estaria, e cada INSERT espera
-- o lock da outra. O resultado é deadlock, erro 1213. O retry é
-- obrigatório nos dois bancos, por erros diferentes.
--
-- Rodar: tools/run src/race_conditions/check_for_absence/mysql/06_serializable_is_locking.sql

-- @setup
DROP TABLE IF EXISTS bookings;
CREATE TABLE bookings (
    id      BIGINT AUTO_INCREMENT PRIMARY KEY,
    room_id INT NOT NULL,
    day     DATE NOT NULL,
    guest   VARCHAR(50) NOT NULL,
    KEY bookings_room_day (room_id, day)
) ENGINE = InnoDB;

-- @A [valor 0]
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
START TRANSACTION;
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- @B [valor 0]  a leitura de B convive com a de A: locks compartilhados
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
START TRANSACTION;
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- @A [bloqueia, depois linhas 1]  o INSERT de A espera o lock compartilhado de B
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'ana');

-- @B [erro 1213]  o INSERT de B espera o de A: ciclo, B é abortada
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'bia');

-- @A
COMMIT;

-- @B [valor 1]  B repete a transação do início: agora vê a reserva de ana e responde "já reservado"
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
START TRANSACTION;
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- @B
ROLLBACK;

-- 20 requisições com o código ingênuo do exemplo 01, em SERIALIZABLE, sem retry.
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
        DO SLEEP(0.05);
        INSERT INTO bookings (room_id, day, guest) VALUES (p_room, p_day, p_guest);
        COMMIT;
        SELECT 'booked' AS result;
    END IF;
END

-- @paralelo 20 [conta booked 1, erro 1213]  uma reserva; as outras transações morrem em deadlock
SET SESSION TRANSACTION ISOLATION LEVEL SERIALIZABLE;
CALL book_room_naive(1, '2027-01-10', 'guest');

-- @check [valor 1]
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';
