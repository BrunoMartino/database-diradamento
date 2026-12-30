-- Atomicidade · MySQL · 01: transferência tudo-ou-nada
--
-- Uma transferência são duas escritas: o crédito numa conta e o débito na
-- outra. Dentro de uma transação, ou as duas valem ou nenhuma vale. Aqui o
-- crédito entra e o débito falha (o saldo ficaria negativo, a CHECK
-- recusa com o erro 3819): a aplicação dá ROLLBACK e o crédito some
-- junto. No MySQL esse ROLLBACK é obrigação da aplicação: o erro desfaz só
-- o comando que falhou e a transação continua aberta (exemplo 02). Nem
-- toda falha é erro do banco: um UPDATE que não encontra a conta afeta 0
-- linhas sem erro. No fim, 20 transferências simultâneas de 10 saem de uma
-- conta com 50: 5 entram, 15 são desfeitas e o total não muda.
--
-- Rodar: tools/run src/race_conditions/atomicity/mysql/01_transfer_all_or_nothing.sql

-- @setup
DROP TABLE IF EXISTS ledger_accounts;
CREATE TABLE ledger_accounts (
    id      INT PRIMARY KEY,
    owner   VARCHAR(50) NOT NULL,
    balance INT NOT NULL,
    CONSTRAINT ledger_balance_not_negative CHECK (balance >= 0)
) ENGINE = InnoDB;
INSERT INTO ledger_accounts (id, owner, balance) VALUES (1, 'ana', 50), (2, 'bia', 100);

-- Falha no meio: ana tem 50 e tenta transferir 80 para bia.
-- @app [linhas 1]  o crédito em bia entra
START TRANSACTION;
UPDATE ledger_accounts SET balance = balance + 80 WHERE id = 2;

-- @app [valor 180]  dentro da transação, bia já tem 180
SELECT balance FROM ledger_accounts WHERE id = 2;

-- @app [erro 3819]  o débito em ana falha: saldo ficaria -30
UPDATE ledger_accounts SET balance = balance - 80 WHERE id = 1;

-- @app  a aplicação trata o erro desfazendo a transação inteira
ROLLBACK;

-- @check [valor 100]  o crédito de bia foi desfeito junto com o débito que falhou
SELECT balance FROM ledger_accounts WHERE id = 2;

-- @check [valor 150]  o total de dinheiro não mudou
SELECT sum(balance) FROM ledger_accounts;

-- Falha que não é erro do banco: a conta de destino não existe.
-- @app [linhas 1]  o débito em ana entra
START TRANSACTION;
UPDATE ledger_accounts SET balance = balance - 30 WHERE id = 1;

-- @app [linhas 0]  o crédito não encontra a conta 99: 0 linhas, nenhum erro
UPDATE ledger_accounts SET balance = balance + 30 WHERE id = 99;

-- @app  a aplicação conferiu as linhas afetadas e desiste: sem isso, 30 sumiriam
ROLLBACK;

-- @check [valor 150]
SELECT sum(balance) FROM ledger_accounts;

-- Sucesso: as duas escritas valem juntas.
-- @app [linhas 1]
START TRANSACTION;
UPDATE ledger_accounts SET balance = balance - 30 WHERE id = 1;

-- @app [linhas 1]
UPDATE ledger_accounts SET balance = balance + 30 WHERE id = 2;

-- @app
COMMIT;

-- @check [valor 20]  ana ficou com 20, bia com 130
SELECT balance FROM ledger_accounts WHERE id = 1;

-- 20 transferências de 10 ao mesmo tempo, de ana (50) para bia (100). A
-- procedure faz o papel da aplicação: abre a transação e, em qualquer
-- erro, dá ROLLBACK e devolve o erro para quem chamou.
-- @setup
UPDATE ledger_accounts SET balance = CASE id WHEN 1 THEN 50 ELSE 100 END;
DROP PROCEDURE IF EXISTS ledger_transfer;

-- @setup [bloco]
CREATE PROCEDURE ledger_transfer(IN p_from INT, IN p_to INT, IN p_amount INT)
BEGIN
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;   -- desfaz o que a transação já tinha gravado
        RESIGNAL;   -- e devolve o erro original
    END;
    START TRANSACTION;
    UPDATE ledger_accounts SET balance = balance + p_amount WHERE id = p_to;
    IF ROW_COUNT() = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'conta de destino não existe';
    END IF;
    DO SLEEP(0.01);  -- a aplicação trabalhando entre as duas escritas
    UPDATE ledger_accounts SET balance = balance - p_amount WHERE id = p_from;
    IF ROW_COUNT() = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'conta de origem não existe';
    END IF;
    COMMIT;
    SELECT 'transferido' AS result;
END

-- @paralelo 20 [ok 5, erro 3819]  só cabem 5 transferências de 10 em 50
CALL ledger_transfer(1, 2, 10);

-- @check [valor 0]  ana zerou, sem ficar negativa
SELECT balance FROM ledger_accounts WHERE id = 1;

-- @check [valor 150]  bia recebeu só os 5 créditos que vieram com débito: o total continua 150
SELECT sum(balance) FROM ledger_accounts;
