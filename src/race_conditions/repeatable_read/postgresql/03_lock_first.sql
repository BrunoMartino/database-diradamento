-- Repeatable read · PostgreSQL · 03: travar antes de executar
--
-- Para a troca do exemplo 01 terminar como se uma transação rodasse depois
-- da outra, a transação precisa travar antes de olhar para os dados. No
-- PostgreSQL a ordem importa: o snapshot do REPEATABLE READ é tirado no
-- primeiro comando que lê ou grava, e LOCK TABLE não conta. Travando a
-- tabela ANTES do primeiro comando, T2 espera T1 e só então tira o
-- snapshot, já com o resultado de T1: (aa, aa), o resultado serial.
--
-- Travar as linhas com SELECT ... FOR UPDATE não dá o mesmo efeito em
-- REPEATABLE READ: o SELECT já tira o snapshot, T2 espera, e quando acorda
-- a linha mudou depois do snapshot: erro 40001, repetir. Em READ COMMITTED
-- o mesmo FOR UPDATE relê a linha e a troca sai serial, sem erro.
--
-- Rodar: tools/run src/race_conditions/repeatable_read/postgresql/03_lock_first.sql

-- @setup
DROP TABLE IF EXISTS swap_rows;
CREATE TABLE swap_rows (
    id  int  PRIMARY KEY,
    val text NOT NULL
);
INSERT INTO swap_rows (id, val) VALUES (1, 'aa'), (2, 'bb');

-- Lock de tabela antes do primeiro comando.
-- @T1 [linhas 1]  T1 trava a tabela contra outras escritas e troca aa por bb
BEGIN ISOLATION LEVEL REPEATABLE READ;
LOCK TABLE swap_rows IN SHARE ROW EXCLUSIVE MODE;
UPDATE swap_rows SET val = 'bb' WHERE val = 'aa';

-- @T2 [bloqueia]  T2 pede o mesmo lock: espera, ainda sem snapshot
BEGIN ISOLATION LEVEL REPEATABLE READ;
LOCK TABLE swap_rows IN SHARE ROW EXCLUSIVE MODE;

-- @T1
COMMIT;

-- @T2 [linhas 2]  o snapshot de T2 nasce agora, depois de T1: as duas linhas têm bb
UPDATE swap_rows SET val = 'aa' WHERE val = 'bb';

-- @T2
COMMIT;

-- @check [valor 1]  um valor só na tabela (aa, aa): o resultado de T1 depois T2
SELECT count(DISTINCT val) FROM swap_rows;

-- Lock de linha com FOR UPDATE, ainda em REPEATABLE READ.
-- @setup
UPDATE swap_rows SET val = CASE id WHEN 1 THEN 'aa' ELSE 'bb' END;

-- @T1 [linhas 1]  T1 trava as duas linhas e troca aa por bb
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT id FROM swap_rows ORDER BY id FOR UPDATE;
UPDATE swap_rows SET val = 'bb' WHERE val = 'aa';

-- @T2 [bloqueia, depois erro 40001]  T2 tira o snapshot e espera; ao acordar, a linha 1 já não é a do snapshot
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT id FROM swap_rows ORDER BY id FOR UPDATE;

-- @T1
COMMIT;

-- @T2  repetir do início
ROLLBACK;

-- @T2 [linhas 2]  a nova tentativa enxerga o resultado de T1
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT id FROM swap_rows ORDER BY id FOR UPDATE;
UPDATE swap_rows SET val = 'aa' WHERE val = 'bb';

-- @T2
COMMIT;

-- @check [valor 1]  de novo (aa, aa), agora com um retry no caminho
SELECT count(DISTINCT val) FROM swap_rows;

-- O mesmo FOR UPDATE em READ COMMITTED: espera, relê e segue sem erro.
-- @setup
UPDATE swap_rows SET val = CASE id WHEN 1 THEN 'aa' ELSE 'bb' END;

-- @T1 [linhas 1]
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT id FROM swap_rows ORDER BY id FOR UPDATE;
UPDATE swap_rows SET val = 'bb' WHERE val = 'aa';

-- @T2 [bloqueia, depois linhas 2]  T2 espera na fila das linhas
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT id FROM swap_rows ORDER BY id FOR UPDATE;

-- @T1
COMMIT;

-- @T2 [linhas 2]  cada comando de READ COMMITTED tira um snapshot novo: T2 vê bb nas duas
UPDATE swap_rows SET val = 'aa' WHERE val = 'bb';

-- @T2
COMMIT;

-- @check [valor 1]  (aa, aa)
SELECT count(DISTINCT val) FROM swap_rows;
