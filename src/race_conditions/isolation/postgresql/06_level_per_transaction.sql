-- Isolamento · PostgreSQL · 06: o nível se escolhe por transação
--
-- O padrão do PostgreSQL é READ COMMITTED. Uma transação que precisa de
-- outro nível pede só para ela, no BEGIN ou com SET TRANSACTION logo
-- depois. Quando ela termina, a sessão volta ao padrão; as outras sessões
-- e o padrão do banco nunca mudaram.
--
-- Rodar: tools/run src/race_conditions/isolation/postgresql/06_level_per_transaction.sql

-- @A [valor read committed]  o padrão do banco
SHOW default_transaction_isolation;

-- @A [valor repeatable read]  o nível pedido no BEGIN vale para esta transação
BEGIN ISOLATION LEVEL REPEATABLE READ;
SHOW transaction_isolation;

-- @B [valor read committed]  outra sessão, ao mesmo tempo, segue no padrão
BEGIN;
SHOW transaction_isolation;

-- @A
COMMIT;

-- @B
COMMIT;

-- @A [valor serializable]  a outra forma: SET TRANSACTION como primeiro comando da transação
BEGIN;
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
SHOW transaction_isolation;

-- @A
COMMIT;

-- @A [valor read committed]  a transação seguinte da mesma sessão volta ao padrão
BEGIN;
SHOW transaction_isolation;

-- @A
COMMIT;

-- @A [valor read committed]  e o padrão do banco não foi tocado
SHOW default_transaction_isolation;
