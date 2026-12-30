-- Isolamento · MySQL · 03: phantom read
--
-- Phantom read: a transação seleciona um conjunto de linhas por uma
-- condição, outra transação insere uma linha que atende à condição e
-- commita, e a mesma seleção passa a devolver um conjunto diferente.
--   READ COMMITTED: acontece.
--   REPEATABLE READ, só com SELECT comum: não acontece (o SELECT lê do
--     snapshot).
--   REPEATABLE READ, com uma escrita na faixa: ACONTECE. O UPDATE trabalha
--     sobre o dado atual, alcança a linha que o SELECT não via, e a partir
--     daí o SELECT da mesma transação passa a mostrá-la.
--   REPEATABLE READ, com SELECT ... FOR UPDATE na faixa: o lock da faixa
--     segura o INSERT da outra transação, e o fantasma nem chega a existir.
--
-- Rodar: tools/run src/race_conditions/isolation/mysql/03_phantom_read.sql

-- @setup
DROP TABLE IF EXISTS wallets;
CREATE TABLE wallets (
    id      INT PRIMARY KEY,
    owner   VARCHAR(50) NOT NULL,
    balance INT NOT NULL
) ENGINE = InnoDB;
INSERT INTO wallets (id, owner, balance) VALUES (1, 'ana', 100), (2, 'bia', 100);

-- READ COMMITTED: acontece.
-- @R [valor 2]  R conta as carteiras com saldo de 100 ou mais
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
START TRANSACTION;
SELECT count(*) FROM wallets WHERE balance >= 100;

-- @W [linhas 1]  outra transação insere uma carteira que atende à condição e commita
INSERT INTO wallets (id, owner, balance) VALUES (3, 'caio', 500);

-- @R [valor 3]  a mesma contagem, na mesma transação: apareceu uma linha fantasma
SELECT count(*) FROM wallets WHERE balance >= 100;

-- @R
COMMIT;

-- REPEATABLE READ: o SELECT comum não vê o fantasma; a escrita na faixa traz ele para dentro.
-- @R [valor 3]
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
START TRANSACTION;
SELECT count(*) FROM wallets WHERE balance >= 100;

-- @W [linhas 1]
INSERT INTO wallets (id, owner, balance) VALUES (4, 'dani', 900);

-- @R [valor 3]  o SELECT não vê a linha nova
SELECT count(*) FROM wallets WHERE balance >= 100;

-- @R [linhas 4]  o UPDATE na mesma faixa vê: altera 4 linhas, não 3
UPDATE wallets SET balance = balance + 1 WHERE balance >= 100;

-- @R [valor 4]  e agora a contagem da própria transação mudou: o fantasma apareceu
SELECT count(*) FROM wallets WHERE balance >= 100;

-- @R
COMMIT;

-- @check [valor 901]  a linha inserida durante a transação foi alterada por ela
SELECT balance FROM wallets WHERE id = 4;

-- REPEATABLE READ com leitura travada: o INSERT espera.
-- @R [valor 4]  o FOR UPDATE trava as linhas examinadas e os intervalos entre elas
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
START TRANSACTION;
SELECT count(*) FROM wallets WHERE balance >= 100 FOR UPDATE;

-- @W [bloqueia, depois linhas 1]  a outra transação tenta inserir na faixa: fica parada
INSERT INTO wallets (id, owner, balance) VALUES (5, 'edu', 700);

-- @R [linhas 4]  a escrita de R encontra as mesmas 4 linhas que ela contou
UPDATE wallets SET balance = balance + 1 WHERE balance >= 100;

-- @R  só depois do COMMIT de R o INSERT entra
COMMIT;

-- @check [valor 700]  a linha nova entrou depois e ficou intocada
SELECT balance FROM wallets WHERE id = 5;
