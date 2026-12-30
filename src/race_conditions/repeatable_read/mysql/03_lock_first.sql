-- Repeatable read · MySQL · 03: travar antes de executar
--
-- SELECT ... FOR UPDATE como primeiro passo da transação. T2 espera T1 na
-- leitura, e quando acorda lê o dado atual: no InnoDB a leitura com lock
-- não usa o snapshot do REPEATABLE READ. Por isso não existe aqui o erro
-- 40001 do PostgreSQL (ver postgresql/03): T2 simplesmente decide com o
-- valor que T1 deixou. Dentro da mesma transação, o SELECT comum continua
-- mostrando o snapshot antigo e o FOR UPDATE mostra o valor novo.
--
-- Rodar: tools/run src/race_conditions/repeatable_read/mysql/03_lock_first.sql

-- @setup
DROP TABLE IF EXISTS swap_rows;
CREATE TABLE swap_rows (
    id  INT PRIMARY KEY,
    val VARCHAR(10) NOT NULL
) ENGINE = InnoDB;
INSERT INTO swap_rows (id, val) VALUES (1, 'aa'), (2, 'bb');

-- @T1 [linhas 1]  T1 trava as duas linhas e troca aa por bb
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
START TRANSACTION;
SELECT id FROM swap_rows ORDER BY id FOR UPDATE;
UPDATE swap_rows SET val = 'bb' WHERE val = 'aa';

-- @T2 [valor aa]  T2 tira o snapshot com um SELECT comum: linha 1 = aa
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
START TRANSACTION;
SELECT val FROM swap_rows WHERE id = 1;

-- @T2 [bloqueia, depois valor bb]  T2 pede o lock das linhas: espera T1 e, ao acordar, lê o valor atual
SELECT val FROM swap_rows WHERE id = 1 FOR UPDATE;

-- @T1
COMMIT;

-- @T2 [valor aa]  o SELECT comum de T2 continua no snapshot: mesma linha, valor antigo
SELECT val FROM swap_rows WHERE id = 1;

-- @T2 [linhas 2]  o UPDATE, como o FOR UPDATE, trabalha sobre o dado atual: bb nas duas linhas
UPDATE swap_rows SET val = 'aa' WHERE val = 'bb';

-- @T2
COMMIT;

-- @check [valor 1]  um valor só na tabela (aa, aa): o resultado de T1 depois T2
SELECT count(DISTINCT val) FROM swap_rows;
