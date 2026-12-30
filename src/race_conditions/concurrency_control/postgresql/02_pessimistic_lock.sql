-- Controle de concorrência · PostgreSQL · 02: lock pessimista
--
-- SELECT ... FOR UPDATE trava a linha antes de decidir. Quem chega depois
-- espera, acorda quando o primeiro termina e relê o valor já gravado.
--
-- Rodar: tools/run src/race_conditions/concurrency_control/postgresql/02_pessimistic_lock.sql

-- @setup
DROP TABLE IF EXISTS seats;
CREATE TABLE seats (
    id        int  PRIMARY KEY,
    status    text NOT NULL DEFAULT 'free',
    booked_by text,
    version   int  NOT NULL DEFAULT 1
);
INSERT INTO seats (id) VALUES (42);

-- @A [valor free]  A trava a linha e lê
BEGIN;
SELECT status FROM seats WHERE id = 42 FOR UPDATE;

-- @B [bloqueia, depois valor booked]  B pede a mesma linha: fica na fila
BEGIN;
SELECT status FROM seats WHERE id = 42 FOR UPDATE;

-- @A [linhas 1]  A decide com o valor travado
UPDATE seats SET status = 'booked', booked_by = 'ana' WHERE id = 42;

-- @A  o COMMIT libera o lock; B acorda e lê 'booked'
COMMIT;

-- @B  a aplicação de B vê o assento ocupado: desiste e responde 409
ROLLBACK;

-- @check [valor ana]
SELECT booked_by FROM seats WHERE id = 42;

-- Os mesmos 20 clientes do exemplo 01, agora travando antes de decidir.
-- @setup
UPDATE seats SET status = 'free', booked_by = NULL WHERE id = 42;
CREATE OR REPLACE FUNCTION book_seat_locked(p_seat int, p_customer text) RETURNS text AS $$
DECLARE
    v_status text;
BEGIN
    SELECT status INTO v_status FROM seats WHERE id = p_seat FOR UPDATE;
    IF v_status <> 'free' THEN
        RETURN 'taken';
    END IF;
    PERFORM pg_sleep(0.05);  -- a aplicação trabalhando com a linha travada
    UPDATE seats SET status = 'booked', booked_by = p_customer WHERE id = p_seat;
    RETURN 'booked';
END;
$$ LANGUAGE plpgsql;

-- @paralelo 20 [conta booked 1, conta taken 19]  um assento, um "reservado"
SELECT book_seat_locked(42, 'cliente');
