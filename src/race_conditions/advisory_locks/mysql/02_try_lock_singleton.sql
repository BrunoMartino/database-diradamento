-- Advisory locks · MySQL · 02: processo singleton com GET_LOCK(nome, 0)
--
-- Para um processo que só pode ter uma instância rodando, esperar não faz
-- sentido: com timeout 0, GET_LOCK devolve 0 na hora se a chave está com
-- outra sessão. IS_FREE_LOCK e IS_USED_LOCK consultam o estado sem pegar
-- o lock (servem para diagnóstico, não para decidir: entre consultar e
-- pegar, outro pode pegar).
--
-- Rodar: tools/run src/race_conditions/advisory_locks/mysql/02_try_lock_singleton.sql

-- @setup
DROP PROCEDURE IF EXISTS run_billing_sync;

-- @setup [bloco]
CREATE PROCEDURE run_billing_sync()
BEGIN
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN DO RELEASE_LOCK('singleton:billing-sync'); RESIGNAL; END;
    IF GET_LOCK('singleton:billing-sync', 0) IS NOT TRUE THEN
        SELECT 'busy' AS result;  -- já tem uma instância rodando: sai sem fazer nada
    ELSE
        DO SLEEP(0.2);  -- o trabalho do processo
        DO RELEASE_LOCK('singleton:billing-sync');
        SELECT 'ran' AS result;
    END IF;
END

-- @A [valor 1]  A pegou a chave
SELECT GET_LOCK('singleton:billing-sync', 0);

-- @B [valor 0]  B não espera: recebe 0 na hora
SELECT GET_LOCK('singleton:billing-sync', 0);

-- @B [valor 0]  IS_FREE_LOCK: 0 = em uso
SELECT IS_FREE_LOCK('singleton:billing-sync');

-- @B [valor 1]  IS_USED_LOCK devolve o id da conexão dona; aqui, comparado com o de quem pergunta
SELECT IS_USED_LOCK('singleton:billing-sync') <> CONNECTION_ID();

-- @A [valor 1]
SELECT RELEASE_LOCK('singleton:billing-sync');

-- @B [valor 1]  com A fora, a chave está livre
SELECT IS_FREE_LOCK('singleton:billing-sync');

-- @paralelo 20 [conta ran 1, conta busy 19]  20 disparos simultâneos: uma instância roda
CALL run_billing_sync();
