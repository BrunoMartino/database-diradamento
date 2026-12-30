-- Atomicidade · PostgreSQL · 02: o que sobra da transação depois de um erro
--
-- No PostgreSQL um erro em qualquer comando aborta a transação inteira.
-- Dali em diante todo comando é recusado com SQLSTATE 25P02, e até o
-- COMMIT responde ROLLBACK: não existe "commitar o que deu certo". Para
-- sobreviver a um erro previsto, a transação marca um SAVEPOINT antes do
-- comando arriscado e volta a ele com ROLLBACK TO SAVEPOINT: só o trecho
-- depois do savepoint é desfeito. Um comando que altera várias linhas
-- também é atômico sozinho: se uma linha falha, nenhuma é alterada.
--
-- Rodar: tools/run src/race_conditions/atomicity/postgresql/02_error_inside_transaction.sql

-- @setup
DROP TABLE IF EXISTS ledger_accounts;
CREATE TABLE ledger_accounts (
    id      int  PRIMARY KEY,
    owner   text NOT NULL,
    balance int  NOT NULL CHECK (balance >= 0)
);
INSERT INTO ledger_accounts (id, owner, balance) VALUES (1, 'ana', 50), (2, 'bia', 100);

-- Sem savepoint: o erro mata a transação.
-- @app [linhas 1]  o crédito entra
BEGIN;
UPDATE ledger_accounts SET balance = balance + 80 WHERE id = 2;

-- @app [erro 23514]  o débito falha
UPDATE ledger_accounts SET balance = balance - 80 WHERE id = 1;

-- @app [erro 25P02]  a transação está abortada: nem um SELECT passa
SELECT balance FROM ledger_accounts WHERE id = 2;

-- @app  a aplicação "esquece" de tratar o erro e manda COMMIT: o banco responde ROLLBACK
COMMIT;

-- @check [valor 100]  nada foi gravado: o crédito não ficou sem o débito
SELECT balance FROM ledger_accounts WHERE id = 2;

-- Com savepoint: o erro desfaz só o trecho marcado.
-- @app [linhas 1]  o crédito entra
BEGIN;
UPDATE ledger_accounts SET balance = balance + 5 WHERE id = 2;

-- @app [erro 23514]  marca o ponto e tenta o comando arriscado
SAVEPOINT before_risky;
UPDATE ledger_accounts SET balance = balance - 80 WHERE id = 1;

-- @app [valor 105]  volta ao savepoint: a transação continua viva, com o crédito de antes
ROLLBACK TO SAVEPOINT before_risky;
SELECT balance FROM ledger_accounts WHERE id = 2;

-- @app  e o COMMIT agora grava o que ficou
COMMIT;

-- @check [valor 105]
SELECT balance FROM ledger_accounts WHERE id = 2;

-- Um comando só também é tudo-ou-nada: a segunda linha violaria a CHECK.
-- @app [erro 23514]  debitar 60 de todas: bia aguentaria, ana não
UPDATE ledger_accounts SET balance = balance - 60;

-- @check [valor 105]  a linha de bia não foi alterada
SELECT balance FROM ledger_accounts WHERE id = 2;
