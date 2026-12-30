-- Repeatable read · PostgreSQL · 01: a troca de aa por bb com as duas transações abertas
--
-- Duas linhas, uma com aa e outra com bb. T1 troca todo aa por bb; T2
-- troca todo bb por aa. As duas rodam ao mesmo tempo em REPEATABLE READ.
-- Cada uma trabalha sobre o snapshot tirado no seu primeiro comando: T1
-- não vê o aa novo que T2 criou, T2 não vê o bb novo que T1 criou.
-- Ninguém espera, ninguém recebe erro, e o resultado é a troca (bb, aa),
-- que nenhuma ordem serial produziria: T1 depois T2 daria (aa, aa); T2
-- depois T1 daria (bb, bb).
--
-- Rodar: tools/run src/race_conditions/repeatable_read/postgresql/01_swap_concurrent.sql

-- @setup
DROP TABLE IF EXISTS swap_rows;
CREATE TABLE swap_rows (
    id  int  PRIMARY KEY,
    val text NOT NULL
);
INSERT INTO swap_rows (id, val) VALUES (1, 'aa'), (2, 'bb');

-- @T1 [linhas 1]  T1 troca aa por bb: só a linha 1 tem aa
BEGIN ISOLATION LEVEL REPEATABLE READ;
UPDATE swap_rows SET val = 'bb' WHERE val = 'aa';

-- @T2 [linhas 1]  T2 troca bb por aa: no snapshot dela só a linha 2 tem bb. Não espera T1
BEGIN ISOLATION LEVEL REPEATABLE READ;
UPDATE swap_rows SET val = 'aa' WHERE val = 'bb';

-- @T1 [valor 0]  para T1 não sobrou nenhum aa
SELECT count(*) FROM swap_rows WHERE val = 'aa';

-- @T2 [valor 0]  para T2 não sobrou nenhum bb
SELECT count(*) FROM swap_rows WHERE val = 'bb';

-- @T1
COMMIT;

-- @T2  nenhum erro no COMMIT: as duas escreveram em linhas diferentes
COMMIT;

-- @check [valor bb]  a linha 1 ficou com bb...
SELECT val FROM swap_rows WHERE id = 1;

-- @check [valor aa]  ...e a linha 2 com aa: os valores trocaram de lugar
SELECT val FROM swap_rows WHERE id = 2;

-- @check [valor 2]  dois valores diferentes na tabela, o que nenhuma ordem serial deixaria
SELECT count(DISTINCT val) FROM swap_rows;

-- O nível abaixo não muda o resultado: em READ COMMITTED a troca acontece
-- do mesmo jeito. T2 só esperaria T1 se a linha travada por T1 casasse
-- com o filtro de T2, e a versão commitada da linha 1 ainda tem aa.
-- @setup
UPDATE swap_rows SET val = CASE id WHEN 1 THEN 'aa' ELSE 'bb' END;

-- @T1 [linhas 1]
BEGIN ISOLATION LEVEL READ COMMITTED;
UPDATE swap_rows SET val = 'bb' WHERE val = 'aa';

-- @T2 [linhas 1]
BEGIN ISOLATION LEVEL READ COMMITTED;
UPDATE swap_rows SET val = 'aa' WHERE val = 'bb';

-- @T1
COMMIT;

-- @T2
COMMIT;

-- @check [valor 2]  (bb, aa) de novo
SELECT count(DISTINCT val) FROM swap_rows;
