-- Controle de concorrência · PostgreSQL · 05: otimista detectado pelo banco
--
-- Em SERIALIZABLE (e já em REPEATABLE READ) o PostgreSQL percebe que a linha
-- que a transação quer gravar mudou depois do snapshot dela e aborta com
-- SQLSTATE 40001. Ninguém espera lock para ler; quem perde repete a
-- transação inteira.
--
-- Rodar: tools/run src/race_conditions/concurrency_control/postgresql/05_optimistic_serializable.sql

-- @setup
DROP TABLE IF EXISTS seats;
CREATE TABLE seats (
    id        int  PRIMARY KEY,
    status    text NOT NULL DEFAULT 'free',
    booked_by text,
    version   int  NOT NULL DEFAULT 1
);
INSERT INTO seats (id) VALUES (42);

-- @A [valor free]
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT status FROM seats WHERE id = 42;

-- @B [valor free]
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT status FROM seats WHERE id = 42;

-- @A [linhas 1]
UPDATE seats SET status = 'booked', booked_by = 'ana' WHERE id = 42;

-- @A
COMMIT;

-- @B [erro 40001]  o banco detecta que a linha mudou desde o snapshot de B
UPDATE seats SET status = 'booked', booked_by = 'bia' WHERE id = 42;

-- @B  a transação está abortada: ROLLBACK e repetir do início
ROLLBACK;

-- @B [valor booked]  na nova tentativa B já enxerga a reserva de ana
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT status FROM seats WHERE id = 42;

-- @B
ROLLBACK;

-- @check [valor ana]
SELECT booked_by FROM seats WHERE id = 42;
