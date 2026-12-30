-- Repeatable read · MySQL · 02: quando as duas querem a MESMA linha
--
-- No PostgreSQL, a transação em REPEATABLE READ que tenta gravar uma linha
-- alterada depois do snapshot é abortada com 40001 (ver postgresql/02). O
-- InnoDB não tem essa detecção: a segunda espera o lock, acorda e grava.
--   - Se o UPDATE filtra pelo valor (WHERE val = 'aa'), o filtro é
--     reavaliado sobre o dado atual e a escrita afeta 0 linhas, sem erro.
--   - Se a aplicação leu, decidiu e grava pela chave (WHERE id = 1), a
--     escrita entra por cima do que a outra commitou: lost update, em
--     silêncio, dentro do REPEATABLE READ.
-- A proteção no InnoDB é travar na leitura (FOR UPDATE, exemplo 03) ou
-- levar a condição para dentro do UPDATE.
--
-- Rodar: tools/run src/race_conditions/repeatable_read/mysql/02_same_row_conflict.sql

-- @setup
DROP TABLE IF EXISTS swap_rows;
CREATE TABLE swap_rows (
    id  INT PRIMARY KEY,
    val VARCHAR(10) NOT NULL
) ENGINE = InnoDB;
INSERT INTO swap_rows (id, val) VALUES (1, 'aa'), (2, 'bb');

-- Filtro pelo valor: reavaliado quando T2 acorda.
-- @T1 [linhas 1]  T1 troca aa por bb
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
START TRANSACTION;
UPDATE swap_rows SET val = 'bb' WHERE val = 'aa';

-- @T2 [bloqueia, depois linhas 0]  T2 troca aa por cc: quer a mesma linha 1, espera T1
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
START TRANSACTION;
UPDATE swap_rows SET val = 'cc' WHERE val = 'aa';

-- @T1  T1 confirma; T2 acorda sem erro e sem linha para trocar
COMMIT;

-- @T2
COMMIT;

-- @check [valor bb]  a escrita de T1 ficou
SELECT val FROM swap_rows WHERE id = 1;

-- Ler, decidir na aplicação e gravar pela chave: lost update sem erro.
-- @setup
UPDATE swap_rows SET val = 'aa' WHERE id = 1;

-- @T2 [valor aa]  T2 lê a linha 1 e decide trocar por cc
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
START TRANSACTION;
SELECT val FROM swap_rows WHERE id = 1;

-- @T1 [linhas 1]  enquanto isso T1 troca a linha 1 por bb e commita
UPDATE swap_rows SET val = 'bb' WHERE id = 1;

-- @T2 [valor aa]  o snapshot de T2 continua mostrando aa: a leitura é repetível
SELECT val FROM swap_rows WHERE id = 1;

-- @T2 [linhas 1]  T2 grava a decisão tomada com o valor antigo: o InnoDB aceita
UPDATE swap_rows SET val = 'cc' WHERE id = 1;

-- @T2
COMMIT;

-- @check [valor cc]  o bb de T1 foi sobrescrito por uma transação que nunca o viu
SELECT val FROM swap_rows WHERE id = 1;
