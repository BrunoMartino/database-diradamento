-- Repeatable read · PostgreSQL · 02: quando as duas querem a MESMA linha
--
-- O exemplo 01 passou sem erro porque T1 e T2 escreveram em linhas
-- diferentes. Quando as duas tentam gravar a mesma linha, o REPEATABLE
-- READ do PostgreSQL reage: a segunda espera a primeira terminar e, se a
-- primeira commitou, é abortada com SQLSTATE 40001 (could not serialize
-- access due to concurrent update). A linha mudou depois do snapshot, e a
-- transação não pode gravar por cima de algo que não viu. O tratamento é
-- ROLLBACK e repetir a transação inteira, que então parte de um snapshot
-- novo.
--
-- Rodar: tools/run src/race_conditions/repeatable_read/postgresql/02_same_row_conflict.sql

-- @setup
DROP TABLE IF EXISTS swap_rows;
CREATE TABLE swap_rows (
    id  int  PRIMARY KEY,
    val text NOT NULL
);
INSERT INTO swap_rows (id, val) VALUES (1, 'aa'), (2, 'bb');

-- @T1 [linhas 1]  T1 troca aa por bb
BEGIN ISOLATION LEVEL REPEATABLE READ;
UPDATE swap_rows SET val = 'bb' WHERE val = 'aa';

-- @T2 [bloqueia, depois erro 40001]  T2 troca aa por cc: quer a mesma linha 1, espera T1
BEGIN ISOLATION LEVEL REPEATABLE READ;
UPDATE swap_rows SET val = 'cc' WHERE val = 'aa';

-- @T1  T1 confirma: a linha 1 mudou depois do snapshot de T2, que é abortada
COMMIT;

-- @T2  a transação está abortada: ROLLBACK e repetir do início
ROLLBACK;

-- @T2 [linhas 0]  na nova tentativa o snapshot é novo: não existe mais aa para trocar
BEGIN ISOLATION LEVEL REPEATABLE READ;
UPDATE swap_rows SET val = 'cc' WHERE val = 'aa';

-- @T2
COMMIT;

-- @check [valor bb]  a escrita de T1 não foi sobrescrita
SELECT val FROM swap_rows WHERE id = 1;

-- Se T1 desiste, T2 acorda e grava normalmente.
-- @setup
UPDATE swap_rows SET val = 'aa' WHERE id = 1;

-- @T1 [linhas 1]
BEGIN ISOLATION LEVEL REPEATABLE READ;
UPDATE swap_rows SET val = 'bb' WHERE val = 'aa';

-- @T2 [bloqueia, depois linhas 1]
BEGIN ISOLATION LEVEL REPEATABLE READ;
UPDATE swap_rows SET val = 'cc' WHERE val = 'aa';

-- @T1  T1 desiste: a linha 1 continua como estava no snapshot de T2
ROLLBACK;

-- @T2
COMMIT;

-- @check [valor cc]
SELECT val FROM swap_rows WHERE id = 1;
