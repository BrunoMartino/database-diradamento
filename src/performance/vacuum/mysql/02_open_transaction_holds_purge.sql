-- VACUUM · MySQL · 02: transação aberta segura o purge
--
-- O equivalente do Experimento 3 do PostgreSQL. O purge só descarta do
-- undo log as versões que nenhuma transação aberta ainda pode enxergar. A
-- sessão A abre uma transação (REPEATABLE READ, o padrão do InnoDB) e fica
-- parada: enquanto ela existir, o undo de tudo o que for alterado depois
-- fica guardado. O sinal é o "history list length", que cresce sem parar.
-- Depois do COMMIT de A, o contador cai assim que o purge volta a rodar,
-- o que acontece na escrita seguinte (num servidor parado ele demora).
--   information_schema.INNODB_TRX        quem está com transação aberta, e desde quando
--   INNODB_METRICS trx_rseg_history_len  o history list length
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/vacuum/mysql/02_open_transaction_holds_purge.sql

-- @setup  cópia de 100 mil linhas e uma procedure que faz N updates, cada um na própria transação
DROP TABLE IF EXISTS grades_churn;
CREATE TABLE grades_churn LIKE grades;
INSERT INTO grades_churn SELECT * FROM grades WHERE id <= 100000;
DROP PROCEDURE IF EXISTS vacuum_churn;

-- @setup [bloco]
CREATE PROCEDURE vacuum_churn(how_many INT)
BEGIN
    DECLARE i INT DEFAULT 1;
    WHILE i <= how_many DO
        UPDATE grades_churn SET g = g + 1 WHERE id = i;
        SET i = i + 1;
    END WHILE;
END

-- @A [valor 44]  A abre a transação, lê a nota do id 1 e fica parada
START TRANSACTION WITH CONSISTENT SNAPSHOT;
SELECT CAST(g AS SIGNED) AS grade FROM grades_churn WHERE id = 1;

-- @B  o history list length antes
SELECT `count` AS history_list_length FROM information_schema.innodb_metrics WHERE name = 'trx_rseg_history_len';

-- @B  B faz 3000 updates, cada um numa transação
CALL vacuum_churn(3000);

-- @B [valor >= 3000]  o undo das 3000 transações não pode ser descartado: A ainda pode precisar dele
SELECT SLEEP(3);
SELECT `count` AS history_list_length FROM information_schema.innodb_metrics WHERE name = 'trx_rseg_history_len';

-- @B [valor 45]  para todo mundo a nota do id 1 já é 45
SELECT CAST(g AS SIGNED) AS grade FROM grades_churn WHERE id = 1;

-- @A [valor 44]  para A continua 44: a versão antiga está sendo lida do undo
SELECT CAST(g AS SIGNED) AS grade FROM grades_churn WHERE id = 1;

-- @B [linhas 1]  quem está segurando: a transação aberta há mais tempo
SELECT trx_mysql_thread_id AS session_id, trx_state, trx_started,
       TIMESTAMPDIFF(SECOND, trx_started, NOW()) AS open_seconds, trx_isolation_level
FROM information_schema.innodb_trx
ORDER BY trx_started;

-- @A  A termina
COMMIT;

-- @B [valor < 1000]  com mais 100 escritas o purge volta a trabalhar e descarta o que estava preso
CALL vacuum_churn(100);
SELECT SLEEP(2);
SELECT `count` AS history_list_length FROM information_schema.innodb_metrics WHERE name = 'trx_rseg_history_len';

-- @setup
DROP PROCEDURE vacuum_churn;
DROP TABLE grades_churn;
