-- Atomicidade · MySQL · 02: o que sobra da transação depois de um erro
--
-- No MySQL um erro desfaz só o comando que falhou. A transação continua
-- aberta, com tudo o que os comandos anteriores gravaram, e um COMMIT
-- grava esse resto. É o oposto do PostgreSQL, onde o erro aborta a
-- transação inteira (ver postgresql/02). A consequência: a aplicação que
-- não der ROLLBACK depois do erro commita uma transferência pela metade.
--   erro de constraint (3819, 1062)   desfaz o comando; a transação continua
--   lock wait timeout (1205)          desfaz o comando; a transação continua
--   deadlock (1213)                   desfaz a transação inteira
-- Um comando que altera várias linhas é atômico sozinho: se uma linha
-- falha, nenhuma é alterada.
--
-- Rodar: tools/run src/race_conditions/atomicity/mysql/02_error_inside_transaction.sql

-- @setup
DROP TABLE IF EXISTS ledger_accounts;
CREATE TABLE ledger_accounts (
    id      INT PRIMARY KEY,
    owner   VARCHAR(50) NOT NULL,
    balance INT NOT NULL,
    CONSTRAINT ledger_balance_not_negative CHECK (balance >= 0)
) ENGINE = InnoDB;
INSERT INTO ledger_accounts (id, owner, balance) VALUES (1, 'ana', 50), (2, 'bia', 100);

-- Erro de constraint: a transação continua, e o COMMIT grava a metade.
-- @app [linhas 1]  o crédito entra
START TRANSACTION;
UPDATE ledger_accounts SET balance = balance + 80 WHERE id = 2;

-- @app [erro 3819]  o débito falha
UPDATE ledger_accounts SET balance = balance - 80 WHERE id = 1;

-- @app [valor 180]  a transação segue aberta, com o crédito de antes
SELECT balance FROM ledger_accounts WHERE id = 2;

-- @app  a aplicação "esquece" de tratar o erro e manda COMMIT: o banco aceita
COMMIT;

-- @check [valor 230]  o crédito ficou sem o débito: 80 de dinheiro que não existia
SELECT sum(balance) FROM ledger_accounts;

-- Savepoint: desfazer só um trecho, de propósito.
-- @setup
UPDATE ledger_accounts SET balance = CASE id WHEN 1 THEN 50 ELSE 100 END;

-- @app [linhas 1]  um crédito que deve ficar
START TRANSACTION;
UPDATE ledger_accounts SET balance = balance + 5 WHERE id = 2;

-- @app [linhas 1]  marca o ponto e faz outro crédito
SAVEPOINT before_risky;
UPDATE ledger_accounts SET balance = balance + 80 WHERE id = 2;

-- @app [erro 3819]  o débito correspondente falha
UPDATE ledger_accounts SET balance = balance - 80 WHERE id = 1;

-- @app [valor 105]  volta ao savepoint: o crédito de 80 é desfeito, o de 5 fica
ROLLBACK TO SAVEPOINT before_risky;
SELECT balance FROM ledger_accounts WHERE id = 2;

-- @app
COMMIT;

-- @check [valor 155]
SELECT sum(balance) FROM ledger_accounts;

-- Um comando só também é tudo-ou-nada: a segunda linha violaria a CHECK.
-- @app [erro 3819]  debitar 60 de todas: bia aguentaria, ana não
UPDATE ledger_accounts SET balance = balance - 60;

-- @check [valor 105]  a linha de bia não foi alterada
SELECT balance FROM ledger_accounts WHERE id = 2;

-- Lock wait timeout (1205): só o comando é desfeito.
-- @setup
UPDATE ledger_accounts SET balance = CASE id WHEN 1 THEN 50 ELSE 100 END;

-- @other [linhas 1]  outra sessão segura a linha de ana
START TRANSACTION;
UPDATE ledger_accounts SET balance = balance + 1 WHERE id = 1;

-- @app [linhas 1]  a aplicação credita bia...
SET SESSION innodb_lock_wait_timeout = 1;
START TRANSACTION;
UPDATE ledger_accounts SET balance = balance + 80 WHERE id = 2;

-- @app [erro 1205]  ...e espera 1 s pela linha de ana até desistir
UPDATE ledger_accounts SET balance = balance - 80 WHERE id = 1;

-- @app [valor 180]  a transação continua aberta, com o crédito
SELECT balance FROM ledger_accounts WHERE id = 2;

-- @app
ROLLBACK;

-- @other
ROLLBACK;

-- Deadlock (1213): a transação inteira é desfeita.
-- @app [linhas 1]  a aplicação credita bia
SET SESSION innodb_lock_wait_timeout = 50;
START TRANSACTION;
UPDATE ledger_accounts SET balance = balance + 80 WHERE id = 2;

-- @other [linhas 1]  a outra sessão segura a linha de ana
START TRANSACTION;
UPDATE ledger_accounts SET balance = balance + 1 WHERE id = 1;

-- @other [bloqueia, depois linhas 1]  e pede a linha de bia: espera a aplicação
UPDATE ledger_accounts SET balance = balance + 1 WHERE id = 2;

-- @app [erro 1213]  a aplicação pede a linha de ana: ciclo, o InnoDB aborta a aplicação
UPDATE ledger_accounts SET balance = balance - 80 WHERE id = 1;

-- @other
COMMIT;

-- @app [valor 101]  não há mais transação: o crédito de 80 sumiu; o que se lê é o que a outra sessão commitou
SELECT balance FROM ledger_accounts WHERE id = 2;
