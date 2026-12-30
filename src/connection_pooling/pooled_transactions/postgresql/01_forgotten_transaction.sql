-- Transação no pool · PostgreSQL · 01: a transação esquecida, vista do servidor
--
-- O cliente que o pool emprestou e ninguém devolveu fica, no servidor, como
-- uma sessão "idle in transaction": parada, com a transação aberta e com os
-- locks que ela pegou. Quem precisa da mesma linha espera. Por padrão o
-- PostgreSQL deixa essa sessão aberta para sempre;
-- idle_in_transaction_session_timeout faz o servidor derrubar a sessão que
-- passa do tempo, o que desfaz a transação e solta os locks.
--
-- Rodar: tools/run src/connection_pooling/pooled_transactions/postgresql/01_forgotten_transaction.sql

-- @setup
DROP TABLE IF EXISTS pool_accounts;
CREATE TABLE pool_accounts (id int PRIMARY KEY, balance int NOT NULL);
INSERT INTO pool_accounts VALUES (1, 100), (2, 100);

-- @A [valor 0]  padrão: sem limite para uma sessão parada com transação aberta
SHOW idle_in_transaction_session_timeout;

-- @A [linhas 1]  A debita dentro de uma transação e some (faltou o COMMIT e o release)
SET idle_in_transaction_session_timeout = '2s';
BEGIN;
UPDATE pool_accounts SET balance = balance - 100 WHERE id = 1;

-- @B [valor idle in transaction]  o servidor enxerga a sessão parada com a transação aberta
SELECT state FROM pg_stat_activity
 WHERE datname = current_database() AND pid <> pg_backend_pid() AND xact_start IS NOT NULL;

-- @B [bloqueia, depois linhas 1]  B precisa da mesma linha: espera, até o servidor derrubar A aos 2 s
UPDATE pool_accounts SET balance = balance + 1 WHERE id = 1;

-- @B [valor 101]  o débito de A foi desfeito junto com a sessão; só o crédito de B vale
SELECT balance FROM pool_accounts WHERE id = 1;

-- @A [erro 25P03]  a sessão de A não existe mais: idle_in_transaction_session_timeout
COMMIT;
