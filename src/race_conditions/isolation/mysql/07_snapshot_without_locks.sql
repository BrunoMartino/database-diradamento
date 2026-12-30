-- Isolamento · MySQL · 07: REPEATABLE READ é snapshot, não lock
--
-- Para o SELECT comum ser repetível o InnoDB não trava nada: ele guarda as
-- versões antigas das linhas (MVCC) e a transação continua lendo a versão
-- que valia na primeira leitura. Uma escrita de outra sessão na mesma
-- linha passa na hora, e performance_schema.data_locks não mostra nenhum
-- lock da leitora. O lock só aparece quando a transação pede (FOR SHARE,
-- FOR UPDATE), quando ela escreve, ou em SERIALIZABLE, onde todo SELECT
-- vira FOR SHARE (ver ../serializable/mysql/03_reads_take_locks.sql).
--
-- Rodar: tools/run src/race_conditions/isolation/mysql/07_snapshot_without_locks.sql

-- @setup
DROP TABLE IF EXISTS wallets;
CREATE TABLE wallets (
    id      INT PRIMARY KEY,
    owner   VARCHAR(50) NOT NULL,
    balance INT NOT NULL
) ENGINE = InnoDB;
INSERT INTO wallets (id, owner, balance) VALUES (1, 'ana', 100), (2, 'bia', 100);

-- @R [valor 100]  a leitora abre a transação em REPEATABLE READ e lê a linha 1
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
START TRANSACTION;
SELECT balance FROM wallets WHERE id = 1;

-- @monitor [valor 0]  a leitora não segura lock nenhum na tabela
SELECT count(*) FROM performance_schema.data_locks WHERE object_name = 'wallets';

-- @W [linhas 1]  outra sessão grava a mesma linha e commita: não espera
UPDATE wallets SET balance = 50 WHERE id = 1;

-- @R [valor 100]  a leitora continua lendo a versão antiga
SELECT balance FROM wallets WHERE id = 1;

-- @R [valor 50]  a leitura com lock, na mesma transação, lê o dado atual e segura a linha
SELECT balance FROM wallets WHERE id = 1 FOR SHARE;

-- @monitor [valor 1]  agora existe um lock de registro
SELECT count(*) FROM performance_schema.data_locks WHERE object_name = 'wallets' AND lock_type = 'RECORD';

-- @R
COMMIT;
