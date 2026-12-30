-- Serializable · PostgreSQL · 03: sem índice, o SERIALIZABLE aborta quem nem disputava a mesma linha
--
-- 20 conexões, cada uma lê e incrementa uma linha DIFERENTE de uma tabela
-- de 20.000 linhas. Não existe disputa de verdade. O que muda é como a
-- linha é encontrada:
--   sem índice na coluna do filtro, a leitura varre a tabela e a marca do
--   que foi lido (SIReadLock) vale para a tabela inteira: toda escrita de
--   outra transação conta como conflito e quase todas são abortadas;
--   com índice, a marca fica na linha lida e na página do índice: ninguém
--   é abortado.
-- A granularidade do SIReadLock aparece em pg_locks (relation, page, tuple).
--
-- Rodar: tools/run src/race_conditions/serializable/postgresql/03_index_reduces_conflicts.sql

-- @setup
DROP TABLE IF EXISTS serial_slots;
CREATE TABLE serial_slots (
    id   int PRIMARY KEY,
    code int NOT NULL,
    hits int NOT NULL DEFAULT 0
);
INSERT INTO serial_slots (id, code) SELECT n, n FROM generate_series(1, 20000) AS n;
ANALYZE serial_slots;
DROP SEQUENCE IF EXISTS serial_slot_turn;
CREATE SEQUENCE serial_slot_turn;
DROP FUNCTION IF EXISTS bump_slot();
CREATE FUNCTION bump_slot() RETURNS int AS $$
DECLARE
    -- a sequence entrega um número por chamada: cada conexão fica com um code diferente (1, 1001, 2001, ...)
    v_code int := 1 + (nextval('serial_slot_turn') % 20) * 1000;
    v_hits int;
BEGIN
    SELECT hits INTO v_hits FROM serial_slots WHERE code = v_code;   -- lê
    PERFORM pg_sleep(0.05);                                          -- trabalha
    UPDATE serial_slots SET hits = v_hits + 1 WHERE code = v_code;   -- grava
    RETURN v_code;
END;
$$ LANGUAGE plpgsql;

-- Sem índice em code.
-- @P [valor 0]  uma transação lê uma linha pelo code
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT hits FROM serial_slots WHERE code = 1;

-- @monitor [valor relation]  a leitura varreu a tabela: a marca é da tabela inteira
SELECT DISTINCT locktype FROM pg_locks WHERE mode = 'SIReadLock' ORDER BY locktype;

-- @P
ROLLBACK;

-- @paralelo 20 [ok >0, erro 40001]  20 linhas diferentes, e mesmo assim quase todas abortam
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT bump_slot();
COMMIT;

-- @check [valor <20]  incrementos que entraram
SELECT sum(hits) FROM serial_slots;

-- Com índice em code.
-- @setup
UPDATE serial_slots SET hits = 0 WHERE hits > 0;
CREATE INDEX serial_slots_code_idx ON serial_slots (code);
ANALYZE serial_slots;

-- @P [valor 0]  a mesma leitura
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT hits FROM serial_slots WHERE code = 1;

-- @monitor [linhas 2]  agora a marca é fina: a página do índice e a linha lida
SELECT DISTINCT locktype FROM pg_locks WHERE mode = 'SIReadLock' ORDER BY locktype;

-- @P
ROLLBACK;

-- @paralelo 20 [ok 20]  as mesmas 20 transações: nenhuma abortada
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT bump_slot();
COMMIT;

-- @check [valor 20]  os 20 incrementos entraram
SELECT sum(hits) FROM serial_slots;
