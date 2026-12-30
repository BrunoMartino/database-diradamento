-- Verificar ausência antes de criar · PostgreSQL · 05: advisory lock por chave lógica
--
-- Quando a regra não cabe numa constraint (aqui: no máximo 3 reservas por
-- sala e dia), trava-se o "conceito", não uma linha que ainda não existe.
-- pg_advisory_xact_lock(chave) serializa quem usa a mesma chave e é solto
-- sozinho no fim da transação. O lock tem de ser o primeiro comando: pedir
-- depois de já ter lido alguma coisa reabre a armadilha do snapshot em
-- REPEATABLE READ (exemplo 03).
--
-- Rodar: tools/run src/race_conditions/check_for_absence/postgresql/05_advisory_lock.sql

-- @setup
DROP TABLE IF EXISTS bookings;
CREATE TABLE bookings (
    id      bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    room_id int  NOT NULL,
    day     date NOT NULL,
    guest   text NOT NULL
);
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'ana'), (1, '2027-01-10', 'bia');

-- Já há 2 reservas; cabe mais uma.
-- @A [valor 2]  A trava a chave lógica e conta
BEGIN;
SELECT pg_advisory_xact_lock(hashtext('booking:room:1:2027-01-10'));
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- @B [bloqueia, depois linhas 1]  B pede a mesma chave: espera
BEGIN;
SELECT pg_advisory_xact_lock(hashtext('booking:room:1:2027-01-10'));

-- @C [valor 0]  outra sala, outra chave: C não espera ninguém
BEGIN;
SELECT pg_advisory_xact_lock(hashtext('booking:room:2:2027-01-10'));
SELECT count(*) FROM bookings WHERE room_id = 2 AND day = '2027-01-10';

-- @C
ROLLBACK;

-- @A  A ocupa a terceira vaga; o COMMIT solta o lock sem unlock explícito
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'caio');
COMMIT;

-- @B [valor 3]  B acorda e só então conta: 3 de 3
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- @B  responde "lotado"
ROLLBACK;

-- 20 requisições para uma sala vazia com 3 vagas: sem lock e com lock.
-- @setup
TRUNCATE bookings;
CREATE OR REPLACE FUNCTION book_with_capacity_naive(p_room int, p_day date, p_guest text) RETURNS text AS $$
BEGIN
    IF (SELECT count(*) FROM bookings WHERE room_id = p_room AND day = p_day) >= 3 THEN
        RETURN 'full';
    END IF;
    PERFORM pg_sleep(0.05);
    INSERT INTO bookings (room_id, day, guest) VALUES (p_room, p_day, p_guest);
    RETURN 'booked';
END;
$$ LANGUAGE plpgsql;
CREATE OR REPLACE FUNCTION book_with_capacity_locked(p_room int, p_day date, p_guest text) RETURNS text AS $$
BEGIN
    PERFORM pg_advisory_xact_lock(hashtext('booking:room:' || p_room || ':' || p_day));
    IF (SELECT count(*) FROM bookings WHERE room_id = p_room AND day = p_day) >= 3 THEN
        RETURN 'full';
    END IF;
    PERFORM pg_sleep(0.05);
    INSERT INTO bookings (room_id, day, guest) VALUES (p_room, p_day, p_guest);
    RETURN 'booked';
END;
$$ LANGUAGE plpgsql;

-- @paralelo 20 [conta booked >3]  sem lock: mais reservas que vagas
SELECT book_with_capacity_naive(1, '2027-01-10', 'guest');

-- @setup
TRUNCATE bookings;

-- @paralelo 20 [conta booked 3, conta full 17]  com advisory lock: 3 vagas, 3 reservas
SELECT book_with_capacity_locked(1, '2027-01-10', 'guest');

-- @check [valor 3]
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';
