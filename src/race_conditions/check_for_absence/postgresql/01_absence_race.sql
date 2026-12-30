-- Verificar ausência antes de criar · PostgreSQL · 01: a corrida
--
-- "Já existe reserva para esta sala neste dia? Se não, INSERT." As duas
-- requisições consultam, as duas veem zero linhas e as duas inserem. Estar
-- dentro de uma transação não muda nada: não há linha para disputar.
--
-- Rodar: tools/run src/race_conditions/check_for_absence/postgresql/01_absence_race.sql

-- @setup
DROP TABLE IF EXISTS bookings;
CREATE TABLE bookings (
    id      bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    room_id int  NOT NULL,
    day     date NOT NULL,
    guest   text NOT NULL
);

-- @A [valor 0]  A verifica: ninguém reservou
BEGIN;
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- @B [valor 0]  B verifica: ninguém reservou
BEGIN;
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

-- 20 requisições de uma vez. A função faz o papel da aplicação: verifica,
-- "pensa" 50 ms e insere.
-- @setup
TRUNCATE bookings;
CREATE OR REPLACE FUNCTION book_room_naive(p_room int, p_day date, p_guest text) RETURNS text AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM bookings WHERE room_id = p_room AND day = p_day) THEN
        RETURN 'taken';
    END IF;
    PERFORM pg_sleep(0.05);  -- a aplicação trabalhando entre verificar e criar
    INSERT INTO bookings (room_id, day, guest) VALUES (p_room, p_day, p_guest);
    RETURN 'booked';
END;
$$ LANGUAGE plpgsql;

-- @paralelo 20 [conta booked >1]  uma sala, um dia, várias reservas
SELECT book_room_naive(1, '2027-01-10', 'guest');

-- @check [valor >1]
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';
