-- Isolamento · PostgreSQL · 03: phantom read
--
-- Phantom read: a transação seleciona um conjunto de linhas por uma
-- condição, outra transação insere (ou remove) uma linha que atende à
-- condição e commita, e a mesma seleção passa a devolver um conjunto
-- diferente. No PostgreSQL acontece em READ COMMITTED e NÃO acontece em
-- REPEATABLE READ: nem no SELECT, nem numa escrita sobre a mesma faixa,
-- que também trabalha sobre o snapshot e não toca na linha nova.
--
-- Rodar: tools/run src/race_conditions/isolation/postgresql/03_phantom_read.sql

-- @setup
DROP TABLE IF EXISTS wallets;
CREATE TABLE wallets (
    id      int  PRIMARY KEY,
    owner   text NOT NULL,
    balance int  NOT NULL
);
INSERT INTO wallets (id, owner, balance) VALUES (1, 'ana', 100), (2, 'bia', 100);

-- READ COMMITTED: acontece.
-- @R [valor 2]  R conta as carteiras com saldo de 100 ou mais
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT count(*) FROM wallets WHERE balance >= 100;

-- @W [linhas 1]  outra transação insere uma carteira que atende à condição e commita
INSERT INTO wallets (id, owner, balance) VALUES (3, 'caio', 500);

-- @R [valor 3]  a mesma contagem, na mesma transação: apareceu uma linha fantasma
SELECT count(*) FROM wallets WHERE balance >= 100;

-- @R
COMMIT;

-- REPEATABLE READ: não acontece, nem lendo nem gravando na faixa.
-- @R [valor 3]
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT count(*) FROM wallets WHERE balance >= 100;

-- @W [linhas 1]
INSERT INTO wallets (id, owner, balance) VALUES (4, 'dani', 900);

-- @R [valor 3]  o SELECT não vê a linha nova
SELECT count(*) FROM wallets WHERE balance >= 100;

-- @R [linhas 3]  o UPDATE na mesma faixa também não: altera 3 linhas, não 4
UPDATE wallets SET balance = balance + 1 WHERE balance >= 100;

-- @R [valor 3]  e a contagem continua 3 depois da escrita
SELECT count(*) FROM wallets WHERE balance >= 100;

-- @R
COMMIT;

-- @check [valor 900]  a linha inserida durante a transação ficou intocada
SELECT balance FROM wallets WHERE id = 4;
