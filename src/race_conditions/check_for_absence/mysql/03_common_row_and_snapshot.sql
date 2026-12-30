-- Verificar ausência antes de criar · MySQL · 03: uma linha comum, e a armadilha do snapshot
--
-- FOR UPDATE só ajuda se existir uma linha que todos travem antes de
-- verificar. Aqui é a linha da sala. Funciona, desde que o lock seja a
-- primeira coisa que a transação faz. No REPEATABLE READ do InnoDB a
-- primeira leitura comum fixa o snapshot da transação: se ela acontece
-- antes do lock, a verificação feita "protegida" pelo lock continua vendo
-- o banco de antes, e a reserva duplicada entra. Uma leitura com lock
-- (FOR SHARE, FOR UPDATE) não usa o snapshot: lê o que está confirmado.
--
-- Rodar: tools/run src/race_conditions/check_for_absence/mysql/03_common_row_and_snapshot.sql

-- @setup
DROP TABLE IF EXISTS bookings;
DROP TABLE IF EXISTS rooms;
CREATE TABLE rooms (id INT PRIMARY KEY, name VARCHAR(50) NOT NULL) ENGINE = InnoDB;
CREATE TABLE bookings (
    id      BIGINT AUTO_INCREMENT PRIMARY KEY,
    room_id INT NOT NULL,
    day     DATE NOT NULL,
    guest   VARCHAR(50) NOT NULL,
    KEY bookings_room_day (room_id, day)
) ENGINE = InnoDB;
INSERT INTO rooms (id, name) VALUES (1, 'sala 1');

-- O lock primeiro: travar a sala, verificar, inserir.
-- @A [valor 0]
START TRANSACTION;
SELECT id FROM rooms WHERE id = 1 FOR UPDATE;
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- @B [bloqueia, depois linhas 1]  B para na linha da sala
START TRANSACTION;
SELECT id FROM rooms WHERE id = 1 FOR UPDATE;

-- @A
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'ana');
COMMIT;

-- @B [valor 1]  a primeira leitura comum de B acontece depois do COMMIT de A: vê a reserva
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- @B
ROLLBACK;

-- A armadilha: B faz uma leitura qualquer antes de pedir o lock.
-- @setup
TRUNCATE bookings;

-- @B [valor sala 1]  a primeira consulta de B fixa o snapshot: o banco sem nenhuma reserva
START TRANSACTION;
SELECT name FROM rooms WHERE id = 1;

-- @A [linhas 1]  A trava a sala, verifica, reserva e confirma
START TRANSACTION;
SELECT id FROM rooms WHERE id = 1 FOR UPDATE;
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'ana');

-- @A
COMMIT;

-- @B [linhas 1]  B consegue o lock da sala
SELECT id FROM rooms WHERE id = 1 FOR UPDATE;

-- @B [valor 0]  "protegida" pelo lock, B verifica... e vê o snapshot antigo, vazio
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- @B [valor 1]  a mesma verificação como leitura com lock enxerga a reserva de ana
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10' FOR SHARE;

-- @B [linhas 1]  mas B confiou na leitura comum e insere
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'bia');

-- @B
COMMIT;

-- @check [valor 2]  duas reservas, com todo mundo travando a mesma linha
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- 20 requisições travando a sala antes de qualquer leitura.
-- @setup
TRUNCATE bookings;
DROP PROCEDURE IF EXISTS book_room_locking_room;

-- @setup [bloco]
CREATE PROCEDURE book_room_locking_room(IN p_room INT, IN p_day DATE, IN p_guest VARCHAR(50))
BEGIN
    DECLARE v_room INT;
    DECLARE v_count INT;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    SELECT id INTO v_room FROM rooms WHERE id = p_room FOR UPDATE;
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

-- @paralelo 20 [conta booked 1, conta taken 19]
CALL book_room_locking_room(1, '2027-01-10', 'guest');
