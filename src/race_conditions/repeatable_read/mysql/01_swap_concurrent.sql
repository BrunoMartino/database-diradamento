-- Repeatable read · MySQL · 01: a troca de aa por bb com as duas transações abertas
--
-- Duas linhas, uma com aa e outra com bb. T1 troca todo aa por bb; T2
-- troca todo bb por aa. As duas rodam ao mesmo tempo em REPEATABLE READ,
-- o nível padrão do InnoDB. Aqui a troca (bb, aa) do PostgreSQL NÃO
-- acontece, por dois motivos:
--   1. o UPDATE trava as linhas que examina, não só as que altera (sem
--      índice em val, ele examina a tabela inteira): T2 fica esperando T1;
--   2. o snapshot do REPEATABLE READ vale para SELECT comum. UPDATE, DELETE
--      e SELECT ... FOR UPDATE leem o dado commitado mais recente.
-- Quando T1 commita, T2 acorda, enxerga bb nas duas linhas e troca as
-- duas: (aa, aa), o resultado de T1 depois T2. E isso mesmo com o SELECT
-- de T2, feito antes, tendo mostrado aa na linha 1.
--
-- Rodar: tools/run src/race_conditions/repeatable_read/mysql/01_swap_concurrent.sql

-- @setup
DROP TABLE IF EXISTS swap_rows;
CREATE TABLE swap_rows (
    id  INT PRIMARY KEY,
    val VARCHAR(10) NOT NULL
) ENGINE = InnoDB;
INSERT INTO swap_rows (id, val) VALUES (1, 'aa'), (2, 'bb');

-- @T1 [linhas 1]  T1 troca aa por bb: só a linha 1 tem aa
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
START TRANSACTION;
UPDATE swap_rows SET val = 'bb' WHERE val = 'aa';

-- @monitor [linhas 3]  T1 alterou uma linha, mas travou tudo o que examinou: as duas linhas e o fim do índice
SELECT lock_mode, lock_data FROM performance_schema.data_locks
WHERE object_name = 'swap_rows' AND lock_type = 'RECORD' ORDER BY lock_data;

-- @T2 [valor aa]  T2 tira o snapshot: a linha 1 ainda tem aa (a escrita de T1 não foi commitada)
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
START TRANSACTION;
SELECT val FROM swap_rows WHERE id = 1;

-- @T2 [bloqueia, depois linhas 2]  T2 troca bb por aa: o UPDATE esbarra nas linhas travadas por T1 e espera
UPDATE swap_rows SET val = 'aa' WHERE val = 'bb';

-- @T1  T1 confirma; T2 acorda e o UPDATE dela enxerga o que T1 gravou: 2 linhas, não 1
COMMIT;

-- @T2 [valor 2]  T2 passa a ver aa nas duas linhas
SELECT count(*) FROM swap_rows WHERE val = 'aa';

-- @T2
COMMIT;

-- @check [valor 1]  um valor só na tabela (aa, aa): o resultado de T1 depois T2
SELECT count(DISTINCT val) FROM swap_rows;

-- O contraste: em READ COMMITTED o InnoDB solta o lock das linhas que não
-- casam com o WHERE e, diante de uma linha travada, confere a última
-- versão commitada antes de decidir esperar. T2 não espera, e a troca
-- (bb, aa) acontece.
-- @setup
UPDATE swap_rows SET val = CASE id WHEN 1 THEN 'aa' ELSE 'bb' END;

-- @T1 [linhas 1]
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
START TRANSACTION;
UPDATE swap_rows SET val = 'bb' WHERE val = 'aa';

-- @monitor [linhas 1]  em READ COMMITTED T1 só segura o lock da linha que alterou
SELECT lock_mode, lock_data FROM performance_schema.data_locks
WHERE object_name = 'swap_rows' AND lock_type = 'RECORD' ORDER BY lock_data;

-- @T2 [linhas 1]  não espera: a versão commitada da linha 1 tem aa, não interessa a T2
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
START TRANSACTION;
UPDATE swap_rows SET val = 'aa' WHERE val = 'bb';

-- @T1
COMMIT;

-- @T2
COMMIT;

-- @check [valor 2]  dois valores diferentes na tabela (bb, aa): a troca
SELECT count(DISTINCT val) FROM swap_rows;
