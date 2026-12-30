-- Serializable · MySQL · 01: a troca de aa por bb em SERIALIZABLE
--
-- O mesmo cenário de repeatable_read/mysql/01: T1 troca todo aa por bb, T2
-- troca todo bb por aa, as duas abertas ao mesmo tempo. No InnoDB o
-- SERIALIZABLE é o REPEATABLE READ com um acréscimo: todo SELECT comum
-- dentro de transação vira SELECT ... FOR SHARE. Não há detecção no
-- COMMIT como no PostgreSQL; a ordem serial sai da fila de locks.
--   - Só com os UPDATEs: T2 espera T1 e o resultado é (aa, aa), sem erro.
--   - Com uma leitura antes da escrita (o que a aplicação costuma fazer):
--     as duas leem, cada uma segura um lock compartilhado, nenhuma
--     consegue gravar, e o InnoDB desfaz o ciclo abortando uma com
--     deadlock (1213). A aplicação repete a transação abortada.
--
-- Rodar: tools/run src/race_conditions/serializable/mysql/01_swap_serializable.sql

-- @setup
DROP TABLE IF EXISTS swap_rows;
CREATE TABLE swap_rows (
    id  INT PRIMARY KEY,
    val VARCHAR(10) NOT NULL
) ENGINE = InnoDB;
INSERT INTO swap_rows (id, val) VALUES (1, 'aa'), (2, 'bb');

-- Só escrita: fila.
-- @T1 [linhas 1]  T1 troca aa por bb
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
START TRANSACTION;
UPDATE swap_rows SET val = 'bb' WHERE val = 'aa';

-- @T2 [bloqueia, depois linhas 2]  T2 troca bb por aa: espera T1 terminar
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
START TRANSACTION;
UPDATE swap_rows SET val = 'aa' WHERE val = 'bb';

-- @T1  T1 confirma; T2 acorda e encontra bb nas duas linhas
COMMIT;

-- @T2
COMMIT;

-- @check [valor aa]  (aa, aa): o resultado de T1 depois T2
SELECT min(val) FROM swap_rows;

-- @check [valor 1]
SELECT count(DISTINCT val) FROM swap_rows;

-- Leitura antes da escrita: deadlock.
-- @setup
UPDATE swap_rows SET val = CASE id WHEN 1 THEN 'aa' ELSE 'bb' END;

-- @T1 [valor 1]  T1 conta quantas linhas vai trocar: a leitura deixa lock compartilhado
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
START TRANSACTION;
SELECT count(*) FROM swap_rows WHERE val = 'aa';

-- @T2 [valor 1]  T2 faz o mesmo: lock compartilhado convive com lock compartilhado
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
START TRANSACTION;
SELECT count(*) FROM swap_rows WHERE val = 'bb';

-- @T1 [bloqueia, depois linhas 1]  para gravar, T1 precisa que T2 solte o lock compartilhado
UPDATE swap_rows SET val = 'bb' WHERE val = 'aa';

-- @T2 [erro 1213]  T2 pede o mesmo: ciclo de espera, o InnoDB aborta T2
UPDATE swap_rows SET val = 'aa' WHERE val = 'bb';

-- @T1  com T2 fora, o UPDATE de T1 acorda
COMMIT;

-- @T2 [valor 2]  o retry: a transação de T2 foi desfeita inteira, começa de novo e vê bb nas duas linhas.
--                 SET TRANSACTION vale só para a transação seguinte, então o retry repete o SET
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
START TRANSACTION;
SELECT count(*) FROM swap_rows WHERE val = 'bb';

-- @T2 [linhas 2]
UPDATE swap_rows SET val = 'aa' WHERE val = 'bb';

-- @T2
COMMIT;

-- @check [valor aa]  (aa, aa) de novo, agora com um retry no caminho
SELECT min(val) FROM swap_rows;

-- @check [valor 1]
SELECT count(DISTINCT val) FROM swap_rows;
