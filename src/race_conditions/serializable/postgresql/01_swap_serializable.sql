-- Serializable · PostgreSQL · 01: a troca de aa por bb em SERIALIZABLE
--
-- O mesmo cenário de repeatable_read/postgresql/01: T1 troca todo aa por
-- bb, T2 troca todo bb por aa, as duas abertas ao mesmo tempo. Em
-- SERIALIZABLE o PostgreSQL não enfileira as transações: as duas leem e
-- gravam sem esperar, e o banco anota o que cada uma leu (SIReadLock em
-- pg_locks, uma marca que não bloqueia ninguém). No COMMIT ele confere se
-- o conjunto ainda equivale a alguma ordem serial. A primeira a commitar
-- passa; a segunda é abortada com SQLSTATE 40001. A aplicação repete a
-- transação abortada, que agora enxerga o resultado da primeira, e o
-- estado final é o de uma rodando depois da outra.
--
-- Rodar: tools/run src/race_conditions/serializable/postgresql/01_swap_serializable.sql

-- @setup
DROP TABLE IF EXISTS swap_rows;
CREATE TABLE swap_rows (
    id  int  PRIMARY KEY,
    val text NOT NULL
);
INSERT INTO swap_rows (id, val) VALUES (1, 'aa'), (2, 'bb');

-- @T1 [linhas 1]  T1 troca aa por bb
BEGIN ISOLATION LEVEL SERIALIZABLE;
UPDATE swap_rows SET val = 'bb' WHERE val = 'aa';

-- @T2 [linhas 1]  T2 troca bb por aa: não espera T1, igual ao REPEATABLE READ
BEGIN ISOLATION LEVEL SERIALIZABLE;
UPDATE swap_rows SET val = 'aa' WHERE val = 'bb';

-- @monitor [valor 2]  as duas transações deixaram a marca do que leram
SELECT count(DISTINCT pid) FROM pg_locks WHERE mode = 'SIReadLock';

-- @T1  a primeira a commitar passa
COMMIT;

-- @T2 [erro 40001]  a segunda é abortada no COMMIT: o par não equivale a nenhuma ordem serial
COMMIT;

-- @T2 [linhas 2]  o retry: transação nova, snapshot novo, bb nas duas linhas
BEGIN ISOLATION LEVEL SERIALIZABLE;
UPDATE swap_rows SET val = 'aa' WHERE val = 'bb';

-- @T2
COMMIT;

-- @check [valor aa]  (aa, aa): o resultado de T1 depois T2
SELECT min(val) FROM swap_rows;

-- @check [valor 1]
SELECT count(DISTINCT val) FROM swap_rows;

-- Vence quem commita primeiro, não quem começou primeiro.
-- @setup
UPDATE swap_rows SET val = CASE id WHEN 1 THEN 'aa' ELSE 'bb' END;

-- @T1 [linhas 1]
BEGIN ISOLATION LEVEL SERIALIZABLE;
UPDATE swap_rows SET val = 'bb' WHERE val = 'aa';

-- @T2 [linhas 1]
BEGIN ISOLATION LEVEL SERIALIZABLE;
UPDATE swap_rows SET val = 'aa' WHERE val = 'bb';

-- @T2  desta vez T2 commita antes
COMMIT;

-- @T1 [erro 40001]  e é T1 quem recebe o erro
COMMIT;

-- @T1 [linhas 2]  o retry de T1 enxerga aa nas duas linhas
BEGIN ISOLATION LEVEL SERIALIZABLE;
UPDATE swap_rows SET val = 'bb' WHERE val = 'aa';

-- @T1
COMMIT;

-- @check [valor bb]  (bb, bb): o resultado de T2 depois T1
SELECT min(val) FROM swap_rows;

-- @check [valor 1]
SELECT count(DISTINCT val) FROM swap_rows;
