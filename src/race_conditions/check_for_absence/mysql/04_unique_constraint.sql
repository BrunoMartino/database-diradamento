-- Verificar ausência antes de criar · MySQL · 04: constraint UNIQUE
--
-- Quando a regra é unicidade, a constraint faz o banco ser o árbitro, sem
-- lock manual e sem verificação prévia. O segundo INSERT espera o primeiro
-- decidir (COMMIT ou ROLLBACK) e recebe o erro 1062 (ER_DUP_ENTRY,
-- SQLSTATE 23000), que a aplicação traduz em 409. Duas diferenças para o
-- PostgreSQL: o erro desfaz só o comando, não a transação; e se o primeiro
-- der ROLLBACK com mais de um INSERT esperando, um deles recebe deadlock.
--
-- Rodar: tools/run src/race_conditions/check_for_absence/mysql/04_unique_constraint.sql

-- @setup
DROP TABLE IF EXISTS bookings;
CREATE TABLE bookings (
    id      BIGINT AUTO_INCREMENT PRIMARY KEY,
    room_id INT NOT NULL,
    day     DATE NOT NULL,
    guest   VARCHAR(50) NOT NULL
) ENGINE = InnoDB;
ALTER TABLE bookings ADD CONSTRAINT one_per_room_day UNIQUE (room_id, day);

-- @A [linhas 1]  A insere e ainda não confirmou
START TRANSACTION;
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'ana');

-- @B [bloqueia, depois erro 1062]  B insere a mesma chave: espera para saber se A vai confirmar
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'bia');

-- @A  A confirma: B acorda com chave duplicada
COMMIT;

-- Se quem chegou primeiro desiste, a reserva fica para o segundo.
-- @A [linhas 1]
START TRANSACTION;
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-11', 'ana');

-- @B [bloqueia, depois linhas 1]
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-11', 'bia');

-- @A
ROLLBACK;

-- @check [valor bia]
SELECT guest FROM bookings WHERE room_id = 1 AND day = '2027-01-11';

-- 20 requisições: só o INSERT, sem verificar antes.
-- @paralelo 20 [ok 1, erro 1062]  uma entra, 19 recebem chave duplicada
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-12', 'guest');

-- @check [valor 1]
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-12';

-- Dentro de uma transação, o 1062 desfaz só o INSERT que falhou.
-- @A [erro 1062]
START TRANSACTION;
INSERT INTO bookings (room_id, day, guest) VALUES (2, '2027-01-10', 'ana');
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'ana');

-- @A [valor 1]  a transação continua aberta, com a reserva da sala 2 dentro
SELECT count(*) FROM bookings WHERE room_id = 2;

-- @A  a aplicação decide: aqui, desfaz tudo
ROLLBACK;

-- INSERT IGNORE devolve "0 linhas" no lugar do erro (ver ../../atomic_upsert).
-- @A [linhas 0]
INSERT IGNORE INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'caio');
