-- VACUUM · PostgreSQL · 03: age(relfrozenxid) e o vacuum forçado
--
-- O id de transação (XID) tem 32 bits. Linha antiga precisa ser congelada
-- pelo vacuum antes de o contador dar a volta. age(relfrozenxid) diz há
-- quantas transações a tabela não é congelada por inteiro. Quando passa de
-- autovacuum_freeze_max_age (200 milhões), o autovacuum força a passada,
-- mesmo com o autovacuum desligado na tabela.
--
-- 200 milhões de transações não cabem num exemplo. O limite aceita ser
-- baixado por tabela (mínimo 100 mil): aqui uma tabela pequena, com
-- autovacuum desligado e limite de 100 mil, envelhece 100 mil transações e
-- é limpa assim mesmo. O exemplo espera o autovacuum: cerca de 1 minuto.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/vacuum/postgresql/03_freeze_age.sql

SELECT relname, age(relfrozenxid) FROM pg_class WHERE relname = 'grades';
SHOW autovacuum_freeze_max_age;

DROP TABLE IF EXISTS vacuum_freeze_demo;
CREATE TABLE vacuum_freeze_demo (id int PRIMARY KEY, note text)
WITH (autovacuum_enabled = off, autovacuum_freeze_max_age = 100000, autovacuum_freeze_min_age = 0);
INSERT INTO vacuum_freeze_demo SELECT i, 'x' FROM generate_series(1, 1000) AS i;

-- 100 mil é o menor limite que uma tabela aceita.
DO $$
BEGIN
    ALTER TABLE vacuum_freeze_demo SET (autovacuum_freeze_max_age = 99999);
    RAISE EXCEPTION 'não confere: o limite por tabela aceitou um valor abaixo de 100000';
EXCEPTION WHEN invalid_parameter_value THEN
    NULL;  -- recusado, como esperado
END $$;
SELECT perf_check(true, 'o limite por tabela não aceita menos de 100000 (erro 22023 ao tentar 99999)');

-- Consome 100 mil XIDs: cada volta do laço é uma transação que pede um id.
CREATE PROCEDURE pg_temp.burn_xids(how_many int) LANGUAGE plpgsql AS $$
BEGIN
    FOR i IN 1..how_many LOOP
        PERFORM pg_current_xact_id();
        COMMIT;
    END LOOP;
END $$;
SET synchronous_commit = off;  -- só para o laço não esperar o disco a cada COMMIT
CALL pg_temp.burn_xids(100100);
RESET synchronous_commit;

SELECT relname, age(relfrozenxid), reloptions FROM pg_class WHERE relname = 'vacuum_freeze_demo';
SELECT perf_check(age(relfrozenxid) > 100000, 'a tabela passou do limite: age(relfrozenxid) = ' || age(relfrozenxid))
FROM pg_class WHERE relname = 'vacuum_freeze_demo';

\echo 'esperando o autovacuum forçado'
DO $$
DECLARE
    waited int := 0;
BEGIN
    LOOP
        PERFORM pg_stat_clear_snapshot();
        EXIT WHEN (SELECT last_autovacuum IS NOT NULL FROM pg_stat_user_tables WHERE relname = 'vacuum_freeze_demo');
        IF waited >= 300 THEN
            RAISE EXCEPTION 'não confere: o autovacuum forçado não passou em 5 minutos';
        END IF;
        PERFORM pg_sleep(1);
        waited := waited + 1;
    END LOOP;
END $$;

SELECT c.relname, age(c.relfrozenxid), s.last_autovacuum IS NOT NULL AS autovacuumed, s.n_dead_tup
FROM pg_class AS c JOIN pg_stat_user_tables AS s ON s.relid = c.oid WHERE c.relname = 'vacuum_freeze_demo';
SELECT perf_check(s.last_autovacuum IS NOT NULL AND age(c.relfrozenxid) < 100000,
                  'autovacuum desligado na tabela, e ele passou assim mesmo: age(relfrozenxid) caiu para ' || age(c.relfrozenxid))
FROM pg_class AS c JOIN pg_stat_user_tables AS s ON s.relid = c.oid WHERE c.relname = 'vacuum_freeze_demo';

DROP TABLE vacuum_freeze_demo;
