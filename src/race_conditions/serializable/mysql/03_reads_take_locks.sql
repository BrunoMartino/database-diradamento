-- Serializable · MySQL · 03: em SERIALIZABLE a leitura trava a escrita dos outros
--
-- O que muda do REPEATABLE READ para o SERIALIZABLE no InnoDB é a leitura.
-- Em REPEATABLE READ o SELECT comum lê do snapshot e não segura lock: uma
-- escrita de outra sessão na mesma linha passa na hora. Em SERIALIZABLE o
-- mesmo SELECT deixa um lock compartilhado (S) em cada linha examinada, e
-- a escrita da outra sessão fica parada até a transação leitora terminar.
-- É assim que o InnoDB "remove o paralelismo": leitores passam juntos,
-- mas quem lê segura quem escreve.
--
-- Rodar: tools/run src/race_conditions/serializable/mysql/03_reads_take_locks.sql

-- @setup
DROP TABLE IF EXISTS swap_rows;
CREATE TABLE swap_rows (
    id  INT PRIMARY KEY,
    val VARCHAR(10) NOT NULL
) ENGINE = InnoDB;
INSERT INTO swap_rows (id, val) VALUES (1, 'aa'), (2, 'bb');

-- REPEATABLE READ: quem lê não segura quem escreve.
-- @R [valor aa]  a leitora abre a transação e lê a linha 1
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
START TRANSACTION;
SELECT val FROM swap_rows WHERE id = 1;

-- @monitor [valor 0]  nenhum lock de linha
SELECT count(*) FROM performance_schema.data_locks
WHERE object_name = 'swap_rows' AND lock_type = 'RECORD';

-- @W [linhas 1]  outra sessão grava a mesma linha: passa na hora
UPDATE swap_rows SET val = 'zz' WHERE id = 1;

-- @R [valor aa]  a leitora continua vendo o snapshot
SELECT val FROM swap_rows WHERE id = 1;

-- @R
COMMIT;

-- SERIALIZABLE: a mesma leitura deixa um lock compartilhado.
-- @R [valor zz]
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
START TRANSACTION;
SELECT val FROM swap_rows WHERE id = 1;

-- @monitor [valor S]  o SELECT comum virou leitura com lock
SELECT SUBSTRING_INDEX(lock_mode, ',', 1) AS mode, lock_data FROM performance_schema.data_locks
WHERE object_name = 'swap_rows' AND lock_type = 'RECORD';

-- @W [bloqueia, depois linhas 1]  a escrita da outra sessão fica parada
UPDATE swap_rows SET val = 'yy' WHERE id = 1;

-- @R [valor zz]  a leitora relê: o valor não mudou porque ninguém pôde mudar
SELECT val FROM swap_rows WHERE id = 1;

-- @R  só quando a leitora termina a escrita entra
COMMIT;

-- @check [valor yy]
SELECT val FROM swap_rows WHERE id = 1;
