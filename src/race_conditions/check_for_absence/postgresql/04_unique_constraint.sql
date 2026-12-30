-- Verificar ausência antes de criar · PostgreSQL · 04: constraint UNIQUE
--
-- Quando a regra é unicidade, a constraint faz o banco ser o árbitro, sem
-- lock manual e sem verificação prévia. O segundo INSERT espera o primeiro
-- decidir (COMMIT ou ROLLBACK) e recebe 23505 (unique_violation), que a
-- aplicação traduz em 409.
--
-- Rodar: tools/run src/race_conditions/check_for_absence/postgresql/04_unique_constraint.sql

-- @setup
DROP TABLE IF EXISTS bookings;
CREATE TABLE bookings (
    id      bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    room_id int  NOT NULL,
    day     date NOT NULL,
    guest   text NOT NULL
);
ALTER TABLE bookings ADD CONSTRAINT one_per_room_day UNIQUE (room_id, day);

-- @A [linhas 1]  A insere e ainda não confirmou
BEGIN;
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'ana');

-- @B [bloqueia, depois erro 23505]  B insere a mesma chave: espera para saber se A vai confirmar
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'bia');

-- @A  A confirma: B acorda com chave duplicada
COMMIT;

-- Se quem chegou primeiro desiste, a reserva fica para o segundo.
-- @A [linhas 1]
BEGIN;
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-11', 'ana');

-- @B [bloqueia, depois linhas 1]
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-11', 'bia');

-- @A
ROLLBACK;

-- @check [valor bia]
SELECT guest FROM bookings WHERE room_id = 1 AND day = '2027-01-11';

-- 20 requisições: só o INSERT, sem verificar antes.
-- @paralelo 20 [ok 1, erro 23505]  uma entra, 19 recebem chave duplicada
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-12', 'guest');

-- @check [valor 1]
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-12';

-- Dentro de uma transação, o 23505 aborta tudo o que veio antes dele.
-- @A [erro 23505]
BEGIN;
INSERT INTO bookings (room_id, day, guest) VALUES (2, '2027-01-10', 'ana');
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'ana');

-- @A [erro 25P02]  a transação ficou abortada
SELECT 1;

-- @A
ROLLBACK;

-- @check [valor 0]  a reserva da sala 2, feita antes do erro, foi desfeita junto
SELECT count(*) FROM bookings WHERE room_id = 2;

-- ON CONFLICT DO NOTHING devolve "0 linhas" no lugar do erro (ver ../../atomic_upsert).
-- @A [linhas 0]
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'caio')
ON CONFLICT (room_id, day) DO NOTHING;
