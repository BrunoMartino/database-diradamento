-- Isolamento · PostgreSQL · 07: REPEATABLE READ é snapshot, não lock
--
-- Para a leitura ser repetível o PostgreSQL não trava nada: ele guarda as
-- versões antigas das linhas (MVCC) e a transação continua lendo a versão
-- que valia no início. Uma escrita de outra sessão na mesma linha passa na
-- hora, sem esperar a leitora, e a leitora não espera a escrita. Vale para
-- REPEATABLE READ e para SERIALIZABLE.
--
-- Rodar: tools/run src/race_conditions/isolation/postgresql/07_snapshot_without_locks.sql

-- @setup
DROP TABLE IF EXISTS wallets;
CREATE TABLE wallets (
    id      int  PRIMARY KEY,
    owner   text NOT NULL,
    balance int  NOT NULL
);
INSERT INTO wallets (id, owner, balance) VALUES (1, 'ana', 100), (2, 'bia', 100);

-- @R [valor 100]  a leitora abre a transação em REPEATABLE READ e lê a linha 1
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT balance FROM wallets WHERE id = 1;

-- @monitor [valor 0]  a leitora não segura nenhum lock de linha
SELECT count(*) FROM pg_locks WHERE locktype IN ('tuple', 'transactionid') AND pid <> pg_backend_pid();

-- @W [linhas 1]  outra sessão grava a mesma linha e commita: não espera
UPDATE wallets SET balance = 50 WHERE id = 1;

-- @R [valor 100]  a leitora continua lendo a versão antiga
SELECT balance FROM wallets WHERE id = 1;

-- @R
COMMIT;

-- @R [valor 50]  o mesmo em SERIALIZABLE
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT balance FROM wallets WHERE id = 1;

-- @W [linhas 1]  a escrita passa na hora
UPDATE wallets SET balance = 10 WHERE id = 1;

-- @R [valor 50]
SELECT balance FROM wallets WHERE id = 1;

-- @R
COMMIT;

-- @check [valor 10]
SELECT balance FROM wallets WHERE id = 1;
