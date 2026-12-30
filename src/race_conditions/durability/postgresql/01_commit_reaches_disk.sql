-- Durabilidade · PostgreSQL · 01: o COMMIT só volta depois que o registro está no disco
--
-- A durabilidade do PostgreSQL vem do WAL (write-ahead log): o COMMIT só
-- responde depois que o registro da transação foi gravado e sincronizado
-- no disco. Quem manda nisso é synchronous_commit, que por padrão é on e
-- pode ser afrouxado por transação. Com off, o COMMIT responde antes de o
-- WAL chegar ao disco; o WAL writer grava em seguida (a cada
-- wal_writer_delay). O que se troca: o COMMIT fica mais rápido, e as
-- transações confirmadas nesse intervalo se perdem se o servidor cair.
--
-- A procedure commita e, no mesmo instante, compara a posição do COMMIT no
-- WAL com a posição já sincronizada no disco.
--
-- Rodar: tools/run src/race_conditions/durability/postgresql/01_commit_reaches_disk.sql

-- @setup
DROP TABLE IF EXISTS durable_events;
CREATE TABLE durable_events (
    id   int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    note text NOT NULL
);
DROP PROCEDURE IF EXISTS commit_and_check(text, boolean);
CREATE PROCEDURE commit_and_check(p_mode text, INOUT on_disk boolean) AS $$
DECLARE
    v_commit_lsn pg_lsn;
BEGIN
    PERFORM set_config('synchronous_commit', p_mode, true);  -- vale só para esta transação
    INSERT INTO durable_events (note) VALUES ('synchronous_commit = ' || p_mode);
    COMMIT;
    v_commit_lsn := pg_current_wal_insert_lsn();              -- até onde o WAL foi escrito, com o COMMIT incluído
    on_disk := pg_current_wal_flush_lsn() >= v_commit_lsn;    -- até onde o WAL já está sincronizado no disco
END;
$$ LANGUAGE plpgsql;

-- @app [valor on]  o padrão: durabilidade completa
SHOW synchronous_commit;

-- @app [valor on]  fsync desligado tiraria a garantia de todas as transações; nunca fora de laboratório
SHOW fsync;

-- @app [valor True]  com on, quando o COMMIT volta o registro já está no disco
CALL commit_and_check('on', NULL);

-- @app [valor False]  com off, o COMMIT volta antes: o registro ainda está só na memória do servidor
CALL commit_and_check('off', NULL);

-- @app [valor 200ms]  a janela de perda é curta: o WAL writer acorda neste intervalo
SHOW wal_writer_delay;

-- @app [valor True]  um segundo depois, o registro do COMMIT "off" já foi para o disco
SELECT pg_sleep(1);
SELECT pg_current_wal_flush_lsn() >= pg_current_wal_insert_lsn() AS everything_on_disk;

-- @app [valor on]  o afrouxamento valeu só para aquela transação: a sessão continua em on
SHOW synchronous_commit;

-- @check [valor 2]  as duas linhas estão na tabela; a diferença é o que aconteceria numa queda logo após o COMMIT
SELECT count(*) FROM durable_events;
