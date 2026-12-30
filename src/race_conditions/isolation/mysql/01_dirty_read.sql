-- Isolamento · MySQL · 01: dirty read
--
-- Dirty read: uma transação lê uma mudança que outra transação fez e ainda
-- não commitou. Se a outra der ROLLBACK, a primeira leu um valor que nunca
-- existiu. No InnoDB o fenômeno existe de verdade em READ UNCOMMITTED: a
-- leitora vê o saldo 0 que nunca foi commitado. De READ COMMITTED para
-- cima não acontece. O padrão do MySQL é REPEATABLE READ, então só lê
-- sujo quem pede o nível READ UNCOMMITTED explicitamente. Em SERIALIZABLE
-- a leitora nem chega a ler: fica esperando a transação que escreveu.
--
-- Rodar: tools/run src/race_conditions/isolation/mysql/01_dirty_read.sql

-- @setup
DROP TABLE IF EXISTS wallets;
CREATE TABLE wallets (
    id      INT PRIMARY KEY,
    owner   VARCHAR(50) NOT NULL,
    balance INT NOT NULL
) ENGINE = InnoDB;
INSERT INTO wallets (id, owner, balance) VALUES (1, 'ana', 100), (2, 'bia', 100);

-- @W [linhas 1]  W zera o saldo de ana e não commita
START TRANSACTION;
UPDATE wallets SET balance = 0 WHERE id = 1;

-- @R [valor 0]  em READ UNCOMMITTED, R lê o saldo que W ainda não commitou: dirty read
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;
START TRANSACTION;
SELECT balance FROM wallets WHERE id = 1;

-- @R
COMMIT;

-- @R [valor 100]  em READ COMMITTED, R lê o último valor commitado
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
START TRANSACTION;
SELECT balance FROM wallets WHERE id = 1;

-- @R
COMMIT;

-- @R [valor 100]  no padrão (REPEATABLE READ) também
START TRANSACTION;
SELECT balance FROM wallets WHERE id = 1;

-- @R
COMMIT;

-- @R [bloqueia, depois valor 100]  em SERIALIZABLE o SELECT pede lock na linha: espera W terminar
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
START TRANSACTION;
SELECT balance FROM wallets WHERE id = 1;

-- @W  W desiste: o saldo 0 que R leu em READ UNCOMMITTED nunca existiu; a leitora em SERIALIZABLE acorda
ROLLBACK;

-- @R
COMMIT;

-- @check [valor 100]
SELECT balance FROM wallets WHERE id = 1;
