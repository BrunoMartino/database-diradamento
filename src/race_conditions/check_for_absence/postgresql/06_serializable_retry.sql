-- Verificar ausência antes de criar · PostgreSQL · 06: SERIALIZABLE com retry
--
-- Em SERIALIZABLE ninguém espera e ninguém trava: as duas verificam, as
-- duas inserem, e o banco percebe que o resultado não corresponde a
-- nenhuma ordem em série das duas transações. Uma delas é abortada com
-- 40001 (serialization_failure) e a aplicação repete a transação inteira.
-- Retry não é opcional nesse desenho.
--
-- Rodar: tools/run src/race_conditions/check_for_absence/postgresql/06_serializable_retry.sql

-- @setup
DROP TABLE IF EXISTS bookings;
CREATE TABLE bookings (
    id      bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    room_id int  NOT NULL,
    day     date NOT NULL,
    guest   text NOT NULL
);
CREATE INDEX bookings_room_day ON bookings (room_id, day);

-- @A [valor 0]
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- @B [valor 0]
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- @A [linhas 1]
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'ana');

-- @B [linhas 1]  o INSERT de B também passa: nada espera nada
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'bia');

-- @A  quem confirma primeiro, leva
COMMIT;

-- @B [erro 40001]  o COMMIT de B é recusado
COMMIT;

-- @B [valor 1]  B repete a transação do início: agora vê a reserva de ana e responde "já reservado"
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- @B
ROLLBACK;

-- @check [valor 1]
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- 20 requisições, cada uma numa transação SERIALIZABLE, sem retry.
-- @setup
TRUNCATE bookings;
CREATE OR REPLACE FUNCTION book_room_naive(p_room int, p_day date, p_guest text) RETURNS text AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM bookings WHERE room_id = p_room AND day = p_day) THEN
        RETURN 'taken';
    END IF;
    PERFORM pg_sleep(0.05);
    INSERT INTO bookings (room_id, day, guest) VALUES (p_room, p_day, p_guest);
    RETURN 'booked';
END;
$$ LANGUAGE plpgsql;

-- @paralelo 20 [ok 1, erro 40001]  o mesmo código ingênuo do exemplo 01: uma confirma, as outras recebem 40001
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT book_room_naive(1, '2027-01-10', 'guest');
COMMIT;

-- @check [valor 1]  uma reserva
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';
