-- Durabilidade · MySQL · 01: o COMMIT só volta depois que o registro está no disco
--
-- A durabilidade do InnoDB vem do redo log: com
-- innodb_flush_log_at_trx_commit = 1 (o padrão), cada COMMIT sincroniza
-- (fsync) o redo log antes de responder. Com 2 ou 0 o fsync deixa de
-- acompanhar o COMMIT e passa a ser periódico. O que se troca: menos
-- fsync e COMMIT mais rápido, por transações confirmadas cujo registro
-- ainda não foi sincronizado no disco quando o cliente recebe a resposta.
-- A contagem de fsyncs do redo log (Innodb_os_log_fsyncs) durante 100
-- INSERTs em autocommit mostra a diferença sem depender de cronômetro.
--
-- O que essa janela custa numa queda está em ../crash_test.sh. Neste
-- laboratório (binlog ligado), matar só o processo do MySQL não perdeu
-- transação confirmada com nenhum dos três valores. Em que condições 2 e
-- 0 perdem (queda do sistema operacional ou de energia) não foi verificado.
--
-- A variável é global: o exemplo a altera e a devolve ao padrão no fim.
--
-- Rodar: tools/run src/race_conditions/durability/mysql/01_commit_reaches_disk.sql

-- @setup
SET GLOBAL innodb_flush_log_at_trx_commit = 1;
DROP TABLE IF EXISTS durable_events;
CREATE TABLE durable_events (
    id   INT AUTO_INCREMENT PRIMARY KEY,
    note VARCHAR(50) NOT NULL
) ENGINE = InnoDB;
DROP PROCEDURE IF EXISTS insert_events;

-- @setup [bloco]
CREATE PROCEDURE insert_events(IN p_count INT)
BEGIN
    DECLARE i INT DEFAULT 0;
    WHILE i < p_count DO
        INSERT INTO durable_events (note) VALUES ('evento');  -- autocommit: cada INSERT é uma transação
        SET i = i + 1;
    END WHILE;
END

-- @app [valor 1]  o padrão: durabilidade completa
SELECT @@innodb_flush_log_at_trx_commit;

-- @app [valor 1]  o binlog também é sincronizado a cada COMMIT
SELECT @@sync_binlog;

-- @app [erro 1229]  não dá para afrouxar uma sessão ou uma transação só: a variável é global
SET SESSION innodb_flush_log_at_trx_commit = 2;

-- @app [valor >=100]  com 1: 100 transações, pelo menos 100 fsyncs do redo log
SELECT variable_value INTO @before FROM performance_schema.global_status WHERE variable_name = 'Innodb_os_log_fsyncs';
CALL insert_events(100);
SELECT CAST(variable_value - @before AS UNSIGNED) AS log_fsyncs
FROM performance_schema.global_status WHERE variable_name = 'Innodb_os_log_fsyncs';

-- @app [valor <50]  com 2: as mesmas 100 transações, só os fsyncs periódicos
SET GLOBAL innodb_flush_log_at_trx_commit = 2;
SELECT variable_value INTO @before FROM performance_schema.global_status WHERE variable_name = 'Innodb_os_log_fsyncs';
CALL insert_events(100);
SELECT CAST(variable_value - @before AS UNSIGNED) AS log_fsyncs
FROM performance_schema.global_status WHERE variable_name = 'Innodb_os_log_fsyncs';

-- @app [valor <50]  com 0: idem
SET GLOBAL innodb_flush_log_at_trx_commit = 0;
SELECT variable_value INTO @before FROM performance_schema.global_status WHERE variable_name = 'Innodb_os_log_fsyncs';
CALL insert_events(100);
SELECT CAST(variable_value - @before AS UNSIGNED) AS log_fsyncs
FROM performance_schema.global_status WHERE variable_name = 'Innodb_os_log_fsyncs';

-- @app [valor 1]  de volta ao padrão
SET GLOBAL innodb_flush_log_at_trx_commit = 1;
SELECT @@innodb_flush_log_at_trx_commit;

-- @check [valor 300]  as 300 linhas estão na tabela; a diferença é o que aconteceria numa queda logo após o COMMIT
SELECT count(*) FROM durable_events;
