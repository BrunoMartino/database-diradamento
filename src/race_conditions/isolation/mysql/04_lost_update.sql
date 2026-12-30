-- Isolamento · MySQL · 04: lost update
--
-- Lost update: duas transações leem o mesmo valor, cada uma calcula o novo
-- valor na aplicação e grava. A segunda escrita não leva em conta a
-- primeira, que se perde sem erro. No InnoDB isso acontece em READ
-- COMMITTED e TAMBÉM em REPEATABLE READ, o nível padrão: diferente do
-- PostgreSQL, o InnoDB não recusa a escrita sobre uma linha que mudou
-- depois do snapshot. Em SERIALIZABLE a leitura trava a linha, a disputa
-- termina em deadlock (1213) e nada se perde. A saída que dispensa nível e
-- retry é fazer a conta dentro do UPDATE (balance = balance + 10).
--
-- Rodar: tools/run src/race_conditions/isolation/mysql/04_lost_update.sql

-- @setup
DROP TABLE IF EXISTS wallets;
CREATE TABLE wallets (
    id      INT PRIMARY KEY,
    owner   VARCHAR(50) NOT NULL,
    balance INT NOT NULL
) ENGINE = InnoDB;
INSERT INTO wallets (id, owner, balance) VALUES (1, 'ana', 100), (2, 'bia', 100);

-- REPEATABLE READ (o padrão): acontece.
-- @A [valor 100]  A lê o saldo para depositar 10
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
START TRANSACTION;
SELECT balance FROM wallets WHERE id = 1;

-- @B [valor 100]  B lê o mesmo saldo para depositar 20
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
START TRANSACTION;
SELECT balance FROM wallets WHERE id = 1;

-- @A [linhas 1]  A grava 100 + 10
UPDATE wallets SET balance = 110 WHERE id = 1;

-- @A
COMMIT;

-- @B [linhas 1]  B grava 100 + 20, com o saldo que leu antes do depósito de A: nenhum erro
UPDATE wallets SET balance = 120 WHERE id = 1;

-- @B
COMMIT;

-- @check [valor 120]  deveria ser 130: o depósito de A se perdeu
SELECT balance FROM wallets WHERE id = 1;

-- A mesma disputa com 20 depósitos de 10 ao mesmo tempo. A procedure faz
-- o papel da aplicação: abre a transação no nível pedido, lê, "pensa"
-- 20 ms, grava o valor calculado e registra o depósito em deposit_log.
-- @setup
UPDATE wallets SET balance = 100 WHERE id = 1;
DROP TABLE IF EXISTS deposit_log;
CREATE TABLE deposit_log (wallet_id INT NOT NULL, amount INT NOT NULL) ENGINE = InnoDB;
DROP PROCEDURE IF EXISTS deposit_read_then_write;

-- @setup [bloco]
CREATE PROCEDURE deposit_read_then_write(IN p_wallet INT, IN p_amount INT)
BEGIN
    DECLARE v_balance INT;
    SELECT balance INTO v_balance FROM wallets WHERE id = p_wallet;
    DO SLEEP(0.02);  -- a aplicação trabalhando entre ler e gravar
    UPDATE wallets SET balance = v_balance + p_amount WHERE id = p_wallet;
    INSERT INTO deposit_log VALUES (p_wallet, p_amount);
END

-- @paralelo 20 [ok 20]  READ COMMITTED: os 20 depósitos "deram certo"
SET SESSION TRANSACTION ISOLATION LEVEL READ COMMITTED;
START TRANSACTION;
CALL deposit_read_then_write(1, 10);
COMMIT;

-- @check [valor <100]  saldo final menos os 20 depósitos registrados deveria dar os 100 iniciais: faltou dinheiro
SELECT balance - (SELECT sum(amount) FROM deposit_log) FROM wallets WHERE id = 1;

-- @setup
UPDATE wallets SET balance = 100 WHERE id = 1;
TRUNCATE deposit_log;

-- @paralelo 20 [ok 20]  REPEATABLE READ: os 20 também "deram certo"
SET SESSION TRANSACTION ISOLATION LEVEL REPEATABLE READ;
START TRANSACTION;
CALL deposit_read_then_write(1, 10);
COMMIT;

-- @check [valor <100]  e faltou dinheiro do mesmo jeito
SELECT balance - (SELECT sum(amount) FROM deposit_log) FROM wallets WHERE id = 1;

-- @setup
UPDATE wallets SET balance = 100 WHERE id = 1;
TRUNCATE deposit_log;

-- @paralelo 20 [ok >0, erro 1213]  SERIALIZABLE: a leitura trava; quase todos terminam em deadlock
SET SESSION TRANSACTION ISOLATION LEVEL SERIALIZABLE;
START TRANSACTION;
CALL deposit_read_then_write(1, 10);
COMMIT;

-- @check [valor 100]  o saldo bate com os depósitos que commitaram: nada se perdeu (os abortados têm de repetir)
SELECT balance - (SELECT sum(amount) FROM deposit_log) FROM wallets WHERE id = 1;

-- @setup
UPDATE wallets SET balance = 100 WHERE id = 1;

-- @paralelo 20 [ok 20, afetadas 20]  a conta dentro do UPDATE: sem nível especial, sem erro, sem retry
UPDATE wallets SET balance = balance + 10 WHERE id = 1;

-- @check [valor 300]  100 + 20 x 10
SELECT balance FROM wallets WHERE id = 1;
