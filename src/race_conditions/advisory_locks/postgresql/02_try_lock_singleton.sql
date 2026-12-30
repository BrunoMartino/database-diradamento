-- Advisory locks · PostgreSQL · 02: processo singleton com pg_try_advisory_xact_lock
--
-- Para um processo que só pode ter uma instância rodando (um sync, um
-- cron que não pode sobrepor), esperar não faz sentido: quem não consegue
-- o lock desiste. A versão "try" não bloqueia: devolve true se pegou e
-- false se a chave está com outro.
--
-- Rodar: tools/run src/race_conditions/advisory_locks/postgresql/02_try_lock_singleton.sql

-- @setup
CREATE OR REPLACE FUNCTION run_billing_sync() RETURNS text AS $$
BEGIN
    IF NOT pg_try_advisory_xact_lock(hashtext('singleton:billing-sync')) THEN
        RETURN 'busy';  -- já tem uma instância rodando: sai sem fazer nada
    END IF;
    PERFORM pg_sleep(0.2);  -- o trabalho do processo
    RETURN 'ran';
END;
$$ LANGUAGE plpgsql;

-- @A [valor True]  A pegou a chave
BEGIN;
SELECT pg_try_advisory_xact_lock(hashtext('singleton:billing-sync'));

-- @B [valor False]  B não espera: recebe false na hora
BEGIN;
SELECT pg_try_advisory_xact_lock(hashtext('singleton:billing-sync'));

-- @B
COMMIT;

-- @A
COMMIT;

-- @B [valor True]  com A terminada, a chave está livre de novo
SELECT pg_try_advisory_xact_lock(hashtext('singleton:billing-sync'));

-- @paralelo 20 [conta ran 1, conta busy 19]  20 disparos simultâneos: uma instância roda
SELECT run_billing_sync();
