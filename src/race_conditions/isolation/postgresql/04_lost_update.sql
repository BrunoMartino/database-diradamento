-- Isolamento · PostgreSQL · 04: lost update
--
-- Lost update: duas transações leem o mesmo valor, cada uma calcula o novo
-- valor na aplicação e grava. A segunda escrita não leva em conta a
-- primeira, que se perde sem erro. Em READ COMMITTED o PostgreSQL deixa
-- acontecer. Em REPEATABLE READ ele detecta: a transação que grava depois
-- recebe SQLSTATE 40001 e tem de repetir. A terceira saída dispensa nível
-- e retry: fazer a conta dentro do UPDATE (balance = balance + 10).
--
-- Rodar: tools/run src/race_conditions/isolation/postgresql/04_lost_update.sql

-- @setup
DROP TABLE IF EXISTS wallets;
CREATE TABLE wallets (
    id      int  PRIMARY KEY,
    owner   text NOT NULL,
    balance int  NOT NULL
);
INSERT INTO wallets (id, owner, balance) VALUES (1, 'ana', 100), (2, 'bia', 100);

-- READ COMMITTED: acontece.
-- @A [valor 100]  A lê o saldo para depositar 10
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT balance FROM wallets WHERE id = 1;

-- @B [valor 100]  B lê o mesmo saldo para depositar 20
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT balance FROM wallets WHERE id = 1;

-- @A [linhas 1]  A grava 100 + 10
UPDATE wallets SET balance = 110 WHERE id = 1;

-- @A
COMMIT;

-- @B [linhas 1]  B grava 100 + 20, com o saldo que leu antes do depósito de A
UPDATE wallets SET balance = 120 WHERE id = 1;

-- @B
COMMIT;

-- @check [valor 120]  deveria ser 130: o depósito de A se perdeu
SELECT balance FROM wallets WHERE id = 1;

-- REPEATABLE READ: o banco detecta.
-- @setup
UPDATE wallets SET balance = 100 WHERE id = 1;

-- @A [valor 100]
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT balance FROM wallets WHERE id = 1;

-- @B [valor 100]
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT balance FROM wallets WHERE id = 1;

-- @A [linhas 1]
UPDATE wallets SET balance = 110 WHERE id = 1;

-- @A
COMMIT;

-- @B [erro 40001]  a linha mudou depois do snapshot de B: a escrita é recusada
UPDATE wallets SET balance = 120 WHERE id = 1;

-- @B  ROLLBACK e repetir do início
ROLLBACK;

-- @B [valor 110]  na nova tentativa B lê o saldo já com o depósito de A
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT balance FROM wallets WHERE id = 1;

-- @B [linhas 1]
UPDATE wallets SET balance = 130 WHERE id = 1;

-- @B
COMMIT;

-- @check [valor 130]  os dois depósitos entraram
SELECT balance FROM wallets WHERE id = 1;

-- A mesma disputa com 20 depósitos de 10 ao mesmo tempo. A função faz o
-- papel da aplicação: lê, "pensa" 20 ms e grava o valor calculado. Cada
-- depósito que commita deixa uma linha em deposit_log.
-- @setup
UPDATE wallets SET balance = 100 WHERE id = 1;
DROP TABLE IF EXISTS deposit_log;
CREATE TABLE deposit_log (wallet_id int NOT NULL, amount int NOT NULL);
CREATE OR REPLACE FUNCTION deposit_read_then_write(p_wallet int, p_amount int) RETURNS text AS $$
DECLARE
    v_balance int;
BEGIN
    SELECT balance INTO v_balance FROM wallets WHERE id = p_wallet;
    PERFORM pg_sleep(0.02);  -- a aplicação trabalhando entre ler e gravar
    UPDATE wallets SET balance = v_balance + p_amount WHERE id = p_wallet;
    INSERT INTO deposit_log VALUES (p_wallet, p_amount);
    RETURN 'ok';
END;
$$ LANGUAGE plpgsql;

-- @paralelo 20 [ok 20]  READ COMMITTED: os 20 depósitos "deram certo"
SELECT deposit_read_then_write(1, 10);

-- @check [valor <100]  saldo final menos os 20 depósitos registrados deveria dar os 100 iniciais: faltou dinheiro
SELECT balance - (SELECT sum(amount) FROM deposit_log) FROM wallets WHERE id = 1;

-- @setup
UPDATE wallets SET balance = 100 WHERE id = 1;
TRUNCATE deposit_log;

-- @paralelo 20 [ok >0, erro 40001]  REPEATABLE READ: quem gravaria por cima recebe 40001
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT deposit_read_then_write(1, 10);
COMMIT;

-- @check [valor 100]  o saldo bate com os depósitos que commitaram: nada se perdeu (os abortados têm de repetir)
SELECT balance - (SELECT sum(amount) FROM deposit_log) FROM wallets WHERE id = 1;

-- @setup
UPDATE wallets SET balance = 100 WHERE id = 1;

-- @paralelo 20 [ok 20, afetadas 20]  a conta dentro do UPDATE: sem nível especial, sem erro, sem retry
UPDATE wallets SET balance = balance + 10 WHERE id = 1;

-- @check [valor 300]  100 + 20 x 10
SELECT balance FROM wallets WHERE id = 1;
