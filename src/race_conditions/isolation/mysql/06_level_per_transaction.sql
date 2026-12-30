-- Isolamento · MySQL · 06: o nível se escolhe por transação
--
-- O padrão do MySQL é REPEATABLE READ, não READ COMMITTED. Uma transação
-- que precisa de outro nível pede só para ela com SET TRANSACTION antes de
-- START TRANSACTION: vale para a transação seguinte e mais nenhuma. SET
-- SESSION TRANSACTION muda o padrão da sessão; as outras sessões e o
-- padrão do banco (global) continuam como estavam. O nível em uso por uma
-- transação aberta aparece em performance_schema.events_transactions_current.
--
-- Rodar: tools/run src/race_conditions/isolation/mysql/06_level_per_transaction.sql

-- @setup
DROP TABLE IF EXISTS wallets;
CREATE TABLE wallets (
    id      INT PRIMARY KEY,
    owner   VARCHAR(50) NOT NULL,
    balance INT NOT NULL
) ENGINE = InnoDB;
INSERT INTO wallets (id, owner, balance) VALUES (1, 'ana', 100), (2, 'bia', 100);

-- @A [valor REPEATABLE-READ]  o padrão do banco
SELECT @@global.transaction_isolation;

-- @A [valor READ COMMITTED]  o nível pedido com SET TRANSACTION vale para a transação seguinte
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
START TRANSACTION;
SELECT isolation_level FROM performance_schema.events_transactions_current
WHERE thread_id = PS_CURRENT_THREAD_ID();

-- @B [valor REPEATABLE READ]  outra sessão, ao mesmo tempo, segue no padrão
START TRANSACTION;
SELECT isolation_level FROM performance_schema.events_transactions_current
WHERE thread_id = PS_CURRENT_THREAD_ID();

-- @A
COMMIT;

-- @B
COMMIT;

-- @A [valor REPEATABLE READ]  a transação seguinte da mesma sessão já voltou ao padrão
START TRANSACTION;
SELECT isolation_level FROM performance_schema.events_transactions_current
WHERE thread_id = PS_CURRENT_THREAD_ID();

-- @A
COMMIT;

-- @A [valor SERIALIZABLE]  SET SESSION muda o padrão desta sessão, para todas as transações dela
SET SESSION TRANSACTION ISOLATION LEVEL SERIALIZABLE;
START TRANSACTION;
SELECT isolation_level FROM performance_schema.events_transactions_current
WHERE thread_id = PS_CURRENT_THREAD_ID();

-- @A
COMMIT;

-- @A [valor SERIALIZABLE]
SELECT @@session.transaction_isolation;

-- @B [valor REPEATABLE-READ]  as outras sessões não foram afetadas
SELECT @@session.transaction_isolation;

-- @A [valor REPEATABLE-READ]  nem o padrão do banco
SELECT @@global.transaction_isolation;
