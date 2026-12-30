-- Verificar ausência antes de criar · MySQL · 02: FOR UPDATE sobre o que não existe
--
-- No InnoDB em REPEATABLE READ, um SELECT ... FOR UPDATE que não acha
-- linha trava o intervalo do índice onde ela estaria (gap lock). Gap lock
-- não conflita com gap lock: as duas transações passam pela verificação.
-- Só o INSERT conflita, e aí cada uma espera a outra: deadlock, erro 1213.
-- A reserva duplicada não entra, mas a "proteção" é um erro por disputa, e
-- o intervalo travado pode cobrir chaves que não têm nada a ver.
-- Em READ COMMITTED não há gap lock: as duas inserem.
--
-- Rodar: tools/run src/race_conditions/check_for_absence/mysql/02_gap_lock_deadlock.sql

-- @setup
DROP TABLE IF EXISTS bookings;
CREATE TABLE bookings (
    id      BIGINT AUTO_INCREMENT PRIMARY KEY,
    room_id INT NOT NULL,
    day     DATE NOT NULL,
    guest   VARCHAR(50) NOT NULL,
    KEY bookings_room_day (room_id, day)
) ENGINE = InnoDB;
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-01', 'old'), (9, '2027-01-01', 'old');

-- @A [linhas 0]  nenhuma linha devolvida
START TRANSACTION;
SELECT id FROM bookings WHERE room_id = 1 AND day = '2027-01-10' FOR UPDATE;

-- @B [linhas 0]  B faz o mesmo e não espera: gap lock convive com gap lock
START TRANSACTION;
SELECT id FROM bookings WHERE room_id = 1 AND day = '2027-01-10' FOR UPDATE;

-- @check [linhas 2]  dois locks de intervalo (X,GAP) sobre o mesmo ponto do índice
SELECT index_name, lock_mode, lock_status, lock_data FROM performance_schema.data_locks
WHERE object_name = 'bookings' AND lock_type = 'RECORD';

-- @C [bloqueia, depois linhas 1]  uma reserva de OUTRA sala (5) cai no mesmo intervalo: espera
INSERT INTO bookings (room_id, day, guest) VALUES (5, '2027-03-03', 'caio');

-- @A [bloqueia, depois linhas 1]  o INSERT de A espera o gap lock de B
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'ana');

-- @B [erro 1213]  o INSERT de B espera o gap lock de A: ciclo. O InnoDB aborta B
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'bia');

-- @A
COMMIT;

-- @check [valor 1]  uma reserva só, e B recebeu um erro de deadlock em vez de "já reservado"
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- 20 requisições com a verificação em FOR UPDATE.
-- @setup
DELETE FROM bookings WHERE day <> '2027-01-01';
DROP PROCEDURE IF EXISTS book_room_for_update;

-- @setup [bloco]
CREATE PROCEDURE book_room_for_update(IN p_room INT, IN p_day DATE, IN p_guest VARCHAR(50))
BEGIN
    DECLARE v_id BIGINT DEFAULT NULL;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    SELECT id INTO v_id FROM bookings WHERE room_id = p_room AND day = p_day LIMIT 1 FOR UPDATE;
    IF v_id IS NOT NULL THEN
        ROLLBACK;
        SELECT 'taken' AS result;
    ELSE
        DO SLEEP(0.05);
        INSERT INTO bookings (room_id, day, guest) VALUES (p_room, p_day, p_guest);
        COMMIT;
        SELECT 'booked' AS result;
    END IF;
END

-- @paralelo 20 [conta booked 1, erro 1213]  uma reserva, e deadlock para quase todos os outros
CALL book_room_for_update(1, '2027-01-10', 'guest');

-- @check [valor 1]
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- Em READ COMMITTED o FOR UPDATE sobre a ausência não trava nada.
-- @setup
DELETE FROM bookings WHERE day <> '2027-01-01';

-- @A [linhas 0]
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
START TRANSACTION;
SELECT id FROM bookings WHERE room_id = 1 AND day = '2027-01-10' FOR UPDATE;

-- @B [linhas 0]
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
START TRANSACTION;
SELECT id FROM bookings WHERE room_id = 1 AND day = '2027-01-10' FOR UPDATE;

-- @A [linhas 1]
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'ana');

-- @B [linhas 1]
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'bia');

-- @A
COMMIT;

-- @B
COMMIT;

-- @check [valor 2]  duas reservas
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';
