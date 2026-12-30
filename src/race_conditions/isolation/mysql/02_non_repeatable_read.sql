-- Isolamento · MySQL · 02: non-repeatable read
--
-- Non-repeatable read: a transação lê um valor, repete exatamente a mesma
-- leitura e recebe um valor diferente, porque outra transação alterou a
-- linha e commitou no intervalo. Acontece em READ COMMITTED, onde cada
-- comando enxerga o que estava commitado quando ele começou. Não acontece
-- em REPEATABLE READ, o padrão do MySQL, onde o SELECT comum enxerga o que
-- estava commitado na primeira leitura da transação.
--
-- Rodar: tools/run src/race_conditions/isolation/mysql/02_non_repeatable_read.sql

-- @setup
DROP TABLE IF EXISTS wallets;
CREATE TABLE wallets (
    id      INT PRIMARY KEY,
    owner   VARCHAR(50) NOT NULL,
    balance INT NOT NULL
) ENGINE = InnoDB;
INSERT INTO wallets (id, owner, balance) VALUES (1, 'ana', 100), (2, 'bia', 100);

-- READ COMMITTED: acontece.
-- @R [valor 100]  R lê o saldo de ana
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
START TRANSACTION;
SELECT balance FROM wallets WHERE id = 1;

-- @W [linhas 1]  outra transação altera o saldo e commita (autocommit)
UPDATE wallets SET balance = 50 WHERE id = 1;

-- @R [valor 50]  a mesma leitura, na mesma transação, devolve outro valor
SELECT balance FROM wallets WHERE id = 1;

-- @R
COMMIT;

-- REPEATABLE READ: não acontece.
-- @R [valor 50]  R lê o saldo de ana
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
START TRANSACTION;
SELECT balance FROM wallets WHERE id = 1;

-- @W [linhas 1]  a outra transação altera de novo e commita
UPDATE wallets SET balance = 10 WHERE id = 1;

-- @R [valor 50]  R continua lendo o valor da primeira leitura
SELECT balance FROM wallets WHERE id = 1;

-- @R
COMMIT;

-- @R [valor 10]  fora da transação, o valor novo aparece
SELECT balance FROM wallets WHERE id = 1;
