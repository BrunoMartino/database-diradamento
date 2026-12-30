-- Verificar ausência antes de criar · PostgreSQL · 02: FOR UPDATE não tem o que travar
--
-- SELECT ... FOR UPDATE trava as linhas que devolve. Quando a verificação
-- é de ausência, ela devolve zero linhas: o lock não trava nada, ninguém
-- espera, e as duas inserem.
--
-- Rodar: tools/run src/race_conditions/check_for_absence/postgresql/02_nothing_to_lock.sql

-- @setup
DROP TABLE IF EXISTS bookings;
CREATE TABLE bookings (
    id      bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    room_id int  NOT NULL,
    day     date NOT NULL,
    guest   text NOT NULL
);
CREATE INDEX bookings_room_day ON bookings (room_id, day);

-- @A [linhas 0]  nenhuma linha devolvida, nenhuma linha travada
BEGIN;
SELECT id FROM bookings WHERE room_id = 1 AND day = '2027-01-10' FOR UPDATE;

-- @B [linhas 0]  B faz o mesmo e não espera ninguém
BEGIN;
SELECT id FROM bookings WHERE room_id = 1 AND day = '2027-01-10' FOR UPDATE;

-- @A [linhas 1]
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'ana');

-- @B [linhas 1]
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'bia');

-- @A
COMMIT;

-- @B
COMMIT;

-- @check [valor 2]  duas reservas, com FOR UPDATE e tudo
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- @setup
TRUNCATE bookings;
CREATE OR REPLACE FUNCTION book_room_for_update(p_room int, p_day date, p_guest text) RETURNS text AS $$
BEGIN
    PERFORM 1 FROM bookings WHERE room_id = p_room AND day = p_day FOR UPDATE;
    IF FOUND THEN
        RETURN 'taken';
    END IF;
    PERFORM pg_sleep(0.05);
    INSERT INTO bookings (room_id, day, guest) VALUES (p_room, p_day, p_guest);
    RETURN 'booked';
END;
$$ LANGUAGE plpgsql;

-- @paralelo 20 [ok 20, conta booked >1]  nenhum erro, nenhuma espera, várias reservas
SELECT book_room_for_update(1, '2027-01-10', 'guest');
