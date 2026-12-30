-- Verificar ausência antes de criar · MySQL · 05: lock nomeado por chave lógica
--
-- Quando a regra não cabe numa constraint (aqui: no máximo 3 reservas por
-- sala e dia), trava-se o "conceito", não uma linha que ainda não existe.
-- O equivalente do advisory lock no MySQL é GET_LOCK(nome, timeout): um
-- mutex com nome, da sessão, que NÃO é solto por COMMIT nem por ROLLBACK.
-- A ordem que funciona: GET_LOCK, transação inteira, RELEASE_LOCK. Pegar
-- o lock antes de abrir a transação também evita a armadilha do snapshot
-- (exemplo 03). Mais sobre GET_LOCK em ../../advisory_locks.
--
-- Rodar: tools/run src/race_conditions/check_for_absence/mysql/05_named_lock.sql

-- @setup
DROP TABLE IF EXISTS bookings;
CREATE TABLE bookings (
    id      BIGINT AUTO_INCREMENT PRIMARY KEY,
    room_id INT NOT NULL,
    day     DATE NOT NULL,
    guest   VARCHAR(50) NOT NULL,
    KEY bookings_room_day (room_id, day)
) ENGINE = InnoDB;
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'ana'), (1, '2027-01-10', 'bia');

-- Já há 2 reservas; cabe mais uma.
-- @A [valor 1]  A pega o lock da chave lógica (1 = conseguiu)
SELECT GET_LOCK('booking:room:1:2027-01-10', 10);

-- @A [valor 2]
START TRANSACTION;
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- @B [bloqueia, depois valor 1]  B pede a mesma chave: espera
SELECT GET_LOCK('booking:room:1:2027-01-10', 10);

-- @C [valor 1]  outra sala, outra chave: C não espera ninguém
SELECT GET_LOCK('booking:room:2:2027-01-10', 10);

-- @C [valor 1]
SELECT RELEASE_LOCK('booking:room:2:2027-01-10');

-- @A  A ocupa a terceira vaga e confirma: o COMMIT não solta o lock, B continua esperando
INSERT INTO bookings (room_id, day, guest) VALUES (1, '2027-01-10', 'caio');
COMMIT;

-- @A [valor 1]  só o RELEASE_LOCK acorda B
SELECT RELEASE_LOCK('booking:room:1:2027-01-10');

-- @B [valor 3]  B abre a transação já com o lock: conta 3 de 3 e responde "lotado"
START TRANSACTION;
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';

-- @B [valor 1]
ROLLBACK;
SELECT RELEASE_LOCK('booking:room:1:2027-01-10');

-- 20 requisições para uma sala vazia com 3 vagas: sem lock e com lock.
-- @setup
TRUNCATE bookings;
DROP PROCEDURE IF EXISTS book_with_capacity_naive;
DROP PROCEDURE IF EXISTS book_with_capacity_locked;

-- @setup [bloco]
CREATE PROCEDURE book_with_capacity_naive(IN p_room INT, IN p_day DATE, IN p_guest VARCHAR(50))
BEGIN
    DECLARE v_count INT;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    SELECT count(*) INTO v_count FROM bookings WHERE room_id = p_room AND day = p_day;
    IF v_count >= 3 THEN
        ROLLBACK;
        SELECT 'full' AS result;
    ELSE
        DO SLEEP(0.05);
        INSERT INTO bookings (room_id, day, guest) VALUES (p_room, p_day, p_guest);
        COMMIT;
        SELECT 'booked' AS result;
    END IF;
END

-- @setup [bloco]
CREATE PROCEDURE book_with_capacity_locked(IN p_room INT, IN p_day DATE, IN p_guest VARCHAR(50))
BEGIN
    DECLARE v_count INT;
    DECLARE v_lock VARCHAR(64) DEFAULT CONCAT('booking:room:', p_room, ':', p_day);
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; DO RELEASE_LOCK(v_lock); RESIGNAL; END;
    IF GET_LOCK(v_lock, 10) IS NOT TRUE THEN
        SELECT 'busy' AS result;  -- 0 = esgotou o timeout; NULL = erro
    ELSE
        START TRANSACTION;
        SELECT count(*) INTO v_count FROM bookings WHERE room_id = p_room AND day = p_day;
        IF v_count >= 3 THEN
            ROLLBACK;
            SELECT 'full' AS result;
        ELSE
            DO SLEEP(0.05);
            INSERT INTO bookings (room_id, day, guest) VALUES (p_room, p_day, p_guest);
            COMMIT;
            SELECT 'booked' AS result;
        END IF;
        DO RELEASE_LOCK(v_lock);  -- depois do COMMIT, nunca antes
    END IF;
END

-- @paralelo 20 [conta booked >3]  sem lock: mais reservas que vagas
CALL book_with_capacity_naive(1, '2027-01-10', 'guest');

-- @setup
TRUNCATE bookings;

-- @paralelo 20 [conta booked 3, conta full 17]  com lock nomeado: 3 vagas, 3 reservas
CALL book_with_capacity_locked(1, '2027-01-10', 'guest');

-- @check [valor 3]
SELECT count(*) FROM bookings WHERE room_id = 1 AND day = '2027-01-10';
