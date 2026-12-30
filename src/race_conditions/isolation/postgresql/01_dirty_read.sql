-- Isolamento · PostgreSQL · 01: dirty read
--
-- Dirty read: uma transação lê uma mudança que outra transação fez e ainda
-- não commitou. Se a outra der ROLLBACK, a primeira leu um valor que nunca
-- existiu. No PostgreSQL esse fenômeno não acontece em nível nenhum: o
-- banco aceita READ UNCOMMITTED na sintaxe, mas a transação se comporta
-- como READ COMMITTED e não lê o que não foi commitado.
--
-- Rodar: tools/run src/race_conditions/isolation/postgresql/01_dirty_read.sql

-- @setup
DROP TABLE IF EXISTS wallets;
CREATE TABLE wallets (
    id      int  PRIMARY KEY,
    owner   text NOT NULL,
    balance int  NOT NULL
);
INSERT INTO wallets (id, owner, balance) VALUES (1, 'ana', 100), (2, 'bia', 100);

-- @W [linhas 1]  W zera o saldo de ana e não commita
BEGIN;
UPDATE wallets SET balance = 0 WHERE id = 1;

-- @R [valor read uncommitted]  R pede o nível mais baixo que existe, e o banco aceita o nome
BEGIN ISOLATION LEVEL READ UNCOMMITTED;
SHOW transaction_isolation;

-- @R [valor 100]  mesmo assim R lê o valor commitado: não há dirty read
SELECT balance FROM wallets WHERE id = 1;

-- @R
COMMIT;

-- @R [valor 100]  em READ COMMITTED, o padrão, também não
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT balance FROM wallets WHERE id = 1;

-- @R
COMMIT;

-- @R [valor 100]  em REPEATABLE READ também não
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT balance FROM wallets WHERE id = 1;

-- @R
COMMIT;

-- @W  W desiste: o saldo 0 nunca existiu para ninguém além dela
ROLLBACK;

-- @check [valor 100]
SELECT balance FROM wallets WHERE id = 1;
