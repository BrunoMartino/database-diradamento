-- Verificar ausência antes de criar · PostgreSQL · 03: uma linha comum, e a armadilha do snapshot
--
-- FOR UPDATE só ajuda se existir uma linha que todos travem antes de
-- verificar. Aqui é a linha da sala: quem a trava verifica e insere
-- sozinho. No nível padrão (READ COMMITTED) isso basta, porque cada
-- comando enxerga o que foi confirmado até ele começar. Em REPEATABLE READ
-- aparece a armadilha: a primeira consulta fixa o snapshot da transação;
-- depois de esperar o lock, a verificação continua vendo o banco de antes
-- e a reserva duplicada entra.
--
-- Rodar: tools/run src/race_conditions/check_for_absence/postgresql/03_common_row_and_snapshot.sql

-- @setup
DROP TABLE IF EXISTS bookings;
DROP TABLE IF EXISTS rooms;
CREATE TABLE rooms (id int PRIMARY KEY, name text NOT NULL);
CREATE TABLE bookings (
    id      bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    room_id int  NOT NULL,
    day     date NOT NULL,
    guest   text NOT NULL
);
INSERT INTO rooms (id, name) VALUES (1, 'sala 1');

-- READ COMMITTED: travar a sala, verificar, inserir.
-- @A [valor 0]
BEGIN;
SELECT id FROM rooms WHERE id = 1 FOR UPDATE;
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- @B [bloqueia, depois linhas 1]  B para na linha da sala
BEGIN;
SELECT id FROM rooms WHERE id = 1 FOR UPDATE;

-- @A
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'ana');
COMMIT;

-- @B [valor 1]  B acorda e verifica: a reserva de ana está lá. Responde "já reservado"
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- @B
ROLLBACK;

-- REPEATABLE READ: a mesma sequência, mas B já tinha feito uma consulta antes de pedir o lock.
-- @setup
TRUNCATE bookings;

-- @B [valor sala 1]  a primeira consulta de B fixa o snapshot: o banco sem nenhuma reserva
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT name FROM rooms WHERE id = 1;

-- @A [linhas 1]  A trava a sala, verifica, reserva e confirma
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT id FROM rooms WHERE id = 1 FOR UPDATE;
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'ana');

-- @A
COMMIT;

-- @B [linhas 1]  B consegue o lock: a linha da sala só foi travada, não alterada
SELECT id FROM rooms WHERE id = 1 FOR UPDATE;

-- @B [valor 0]  "protegida" pelo lock, B verifica... e vê o snapshot antigo, vazio
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- @B [linhas 1]
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'bia');

-- @B
COMMIT;

-- @check [valor 2]  duas reservas, com todo mundo travando a mesma linha
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- 20 requisições no nível padrão, travando a sala antes de qualquer leitura.
-- @setup
TRUNCATE bookings;
CREATE OR REPLACE FUNCTION book_room_locking_room(p_room int, p_day date, p_guest text) RETURNS text AS $$
BEGIN
    PERFORM 1 FROM rooms WHERE id = p_room FOR UPDATE;
    IF EXISTS (SELECT 1 FROM bookings WHERE room_id = p_room AND day = p_day) THEN
        RETURN 'taken';
    END IF;
    PERFORM pg_sleep(0.05);
    INSERT INTO bookings (room_id, day, guest) VALUES (p_room, p_day, p_guest);
    RETURN 'booked';
END;
$$ LANGUAGE plpgsql;

-- @paralelo 20 [conta booked 1, conta taken 19]
SELECT book_room_locking_room(1, '2027-01-10', 'guest');
