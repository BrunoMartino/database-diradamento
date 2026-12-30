-- Atomicidade · PostgreSQL · 01: transferência tudo-ou-nada
--
-- Uma transferência são duas escritas: o crédito numa conta e o débito na
-- outra. Dentro de uma transação, ou as duas valem ou nenhuma vale. Aqui o
-- crédito entra e o débito falha (o saldo ficaria negativo, a CHECK
-- recusa): a transação inteira é desfeita e o crédito some junto. Nem toda
-- falha é erro do banco: um UPDATE que não encontra a conta afeta 0 linhas
-- sem erro, e é a aplicação quem tem de dar ROLLBACK. No fim, 20
-- transferências simultâneas de 10 saem de uma conta com 50: 5 entram, 15
-- são desfeitas e o total de dinheiro não muda.
--
-- Rodar: tools/run src/race_conditions/atomicity/postgresql/01_transfer_all_or_nothing.sql

-- @setup
DROP TABLE IF EXISTS ledger_accounts;
CREATE TABLE ledger_accounts (
    id      int  PRIMARY KEY,
    owner   text NOT NULL,
    balance int  NOT NULL CHECK (balance >= 0)
);
INSERT INTO ledger_accounts (id, owner, balance) VALUES (1, 'ana', 50), (2, 'bia', 100);

-- Falha no meio: ana tem 50 e tenta transferir 80 para bia.
-- @app [linhas 1]  o crédito em bia entra
BEGIN;
UPDATE ledger_accounts SET balance = balance + 80 WHERE id = 2;

-- @app [valor 180]  dentro da transação, bia já tem 180
SELECT balance FROM ledger_accounts WHERE id = 2;

-- @app [erro 23514]  o débito em ana falha: saldo ficaria -30
UPDATE ledger_accounts SET balance = balance - 80 WHERE id = 1;

-- @app  a transação é desfeita inteira
ROLLBACK;

-- @check [valor 100]  o crédito de bia foi desfeito junto com o débito que falhou
SELECT balance FROM ledger_accounts WHERE id = 2;

-- @check [valor 150]  o total de dinheiro não mudou
SELECT sum(balance) FROM ledger_accounts;

-- Falha que não é erro do banco: a conta de destino não existe.
-- @app [linhas 1]  o débito em ana entra
BEGIN;
UPDATE ledger_accounts SET balance = balance - 30 WHERE id = 1;

-- @app [linhas 0]  o crédito não encontra a conta 99: 0 linhas, nenhum erro
UPDATE ledger_accounts SET balance = balance + 30 WHERE id = 99;

-- @app  a aplicação conferiu as linhas afetadas e desiste: sem isso, 30 sumiriam
ROLLBACK;

-- @check [valor 150]
SELECT sum(balance) FROM ledger_accounts;

-- Sucesso: as duas escritas valem juntas.
-- @app [linhas 1]
BEGIN;
UPDATE ledger_accounts SET balance = balance - 30 WHERE id = 1;

-- @app [linhas 1]
UPDATE ledger_accounts SET balance = balance + 30 WHERE id = 2;

-- @app
COMMIT;

-- @check [valor 20]  ana ficou com 20, bia com 130
SELECT balance FROM ledger_accounts WHERE id = 1;

-- 20 transferências de 10 ao mesmo tempo, de ana (50) para bia (100). A
-- função faz o papel da aplicação; como roda dentro de um comando só, o
-- erro do débito desfaz também o crédito que ela já tinha feito.
-- @setup
UPDATE ledger_accounts SET balance = CASE id WHEN 1 THEN 50 ELSE 100 END;
CREATE OR REPLACE FUNCTION ledger_transfer(p_from int, p_to int, p_amount int) RETURNS text AS $$
BEGIN
    UPDATE ledger_accounts SET balance = balance + p_amount WHERE id = p_to;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'conta de destino % não existe', p_to;
    END IF;
    PERFORM pg_sleep(0.01);  -- a aplicação trabalhando entre as duas escritas
    UPDATE ledger_accounts SET balance = balance - p_amount WHERE id = p_from;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'conta de origem % não existe', p_from;
    END IF;
    RETURN 'transferido';
END;
$$ LANGUAGE plpgsql;

-- @paralelo 20 [ok 5, erro 23514]  só cabem 5 transferências de 10 em 50
SELECT ledger_transfer(1, 2, 10);

-- @check [valor 0]  ana zerou, sem ficar negativa
SELECT balance FROM ledger_accounts WHERE id = 1;

-- @check [valor 150]  bia recebeu só os 5 créditos que vieram com débito: o total continua 150
SELECT sum(balance) FROM ledger_accounts;
