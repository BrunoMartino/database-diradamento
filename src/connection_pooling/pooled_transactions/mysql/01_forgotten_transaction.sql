-- Transação no pool · MySQL · 01: a transação esquecida, vista do servidor
--
-- A conexão que o pool emprestou e ninguém devolveu fica, no servidor, como
-- uma conexão ociosa (COMMAND = Sleep) com uma transação aberta e com os
-- locks que ela pegou. Quem precisa da mesma linha espera. O MySQL não tem
-- um tempo limite próprio para transação parada: o que existe é
-- wait_timeout, que fecha qualquer conexão ociosa (8 horas por padrão).
-- Quando ele fecha a conexão, a transação é desfeita e os locks são soltos.
--
-- Rodar: tools/run src/connection_pooling/pooled_transactions/mysql/01_forgotten_transaction.sql

-- @setup
DROP TABLE IF EXISTS pool_accounts;
CREATE TABLE pool_accounts (id int PRIMARY KEY, balance int NOT NULL, touched_by bigint);
INSERT INTO pool_accounts (id, balance) VALUES (1, 100), (2, 100);

-- @A [valor 28800]  padrão: uma conexão ociosa só é fechada depois de 8 horas
SELECT @@wait_timeout;

-- @A [linhas 1]  A debita dentro de uma transação e some (faltou o COMMIT e o release)
SET SESSION wait_timeout = 2;
BEGIN;
UPDATE pool_accounts SET balance = balance - 100 WHERE id = 1;

-- @B [valor 1]  o servidor enxerga a conexão parada com a transação aberta
SELECT COUNT(*)
  FROM performance_schema.events_transactions_current e
  JOIN performance_schema.threads t USING (THREAD_ID)
 WHERE e.STATE = 'ACTIVE' AND t.PROCESSLIST_COMMAND = 'Sleep';

-- @B [bloqueia, depois linhas 1]  B precisa da mesma linha: espera, até o servidor fechar a conexão de A aos 2 s
UPDATE pool_accounts SET balance = balance + 1 WHERE id = 1;

-- @B [valor 101]  o débito de A foi desfeito junto com a conexão; só o crédito de B vale
SELECT balance FROM pool_accounts WHERE id = 1;

-- @A [erro 2013]  a conexão de A não existe mais: o cliente descobre no comando seguinte (2013, conexão perdida)
COMMIT;
