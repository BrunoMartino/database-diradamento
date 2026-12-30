-- SELECT FOR UPDATE · MySQL · 05: fila de jobs, FOR UPDATE × NOWAIT × SKIP LOCKED
--
-- Vários workers rodam a mesma consulta de "pegar o próximo job" e seguram
-- o lock enquanto processam (200 ms por job).
--   FOR UPDATE              todos disputam o mesmo job; no InnoDB, quem ficou
--                           esperando é abortado por deadlock (1213) quando o
--                           dono do lock muda o status do job
--   FOR UPDATE NOWAIT       um pega; os outros recebem 3572 em vez de pegar outro
--   FOR UPDATE SKIP LOCKED  cada worker pula as linhas travadas e pega um job diferente
-- Nenhum job é pego duas vezes em nenhum dos três. O índice em (status, id)
-- faz a consulta começar no primeiro job pendente; ele também é a origem
-- do deadlock do FOR UPDATE simples (07_lock_scope mostra os locks).
--
-- Rodar: tools/run src/race_conditions/select_for_update/mysql/05_skip_locked_queue.sql

-- @setup
DROP TABLE IF EXISTS jobs;
CREATE TABLE jobs (
    id        INT AUTO_INCREMENT PRIMARY KEY,
    payload   VARCHAR(50) NOT NULL,
    status    VARCHAR(20) NOT NULL DEFAULT 'pending',
    worker    BIGINT,
    waited_ms INT,
    KEY jobs_status_id (status, id)
) ENGINE = InnoDB;
INSERT INTO jobs (payload) VALUES ('job 1'), ('job 2'), ('job 3'), ('job 4'), ('job 5'), ('job 6'), ('job 7'), ('job 8');

-- @A [valor 1]  A pega o próximo job e fica com a linha travada enquanto trabalha
START TRANSACTION;
SELECT id FROM jobs WHERE status = 'pending' ORDER BY id LIMIT 1 FOR UPDATE SKIP LOCKED;

-- @B [valor 2]  B roda a mesma consulta: pula o job 1 e recebe o 2, sem esperar
START TRANSACTION;
SELECT id FROM jobs WHERE status = 'pending' ORDER BY id LIMIT 1 FOR UPDATE SKIP LOCKED;

-- @C [bloqueia, depois erro 1213]  C sem SKIP LOCKED: para no job 1 e espera A
START TRANSACTION;
SELECT id FROM jobs WHERE status = 'pending' ORDER BY id LIMIT 1 FOR UPDATE;

-- @A [linhas 1]  A termina o job 1: mudar o status mexe no índice que C espera travar. Deadlock, C é abortada
UPDATE jobs SET status = 'done' WHERE id = 1;

-- @A
COMMIT;

-- @B  B desiste (um worker que cai): o ROLLBACK devolve o job 2 à fila
ROLLBACK;

-- @check [valor 2]  o job 2 continua pendente e é o próximo
SELECT id FROM jobs WHERE status = 'pending' ORDER BY id LIMIT 1;

-- Agora com 4 workers ao mesmo tempo. Cada procedure pega um job com uma
-- cláusula diferente, "processa" por 200 ms com a linha travada e anota
-- quanto tempo esperou pelo lock.
-- @setup
DROP PROCEDURE IF EXISTS take_job_for_update;
DROP PROCEDURE IF EXISTS take_job_nowait;
DROP PROCEDURE IF EXISTS take_job_skip_locked;
UPDATE jobs SET status = 'pending', worker = NULL, waited_ms = NULL;

-- @setup [bloco]
CREATE PROCEDURE take_job_for_update()
BEGIN
    DECLARE v_id INT DEFAULT NULL;
    DECLARE v_started DATETIME(6) DEFAULT SYSDATE(6);
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    SELECT id INTO v_id FROM jobs WHERE status = 'pending' ORDER BY id LIMIT 1 FOR UPDATE;
    IF v_id IS NULL THEN
        ROLLBACK;
        SELECT 'empty' AS job;
    ELSE
        UPDATE jobs SET worker = CONNECTION_ID(), waited_ms = TIMESTAMPDIFF(MICROSECOND, v_started, SYSDATE(6)) DIV 1000
        WHERE id = v_id;
        DO SLEEP(0.2);  -- o worker processando o job, com a linha travada
        UPDATE jobs SET status = 'done' WHERE id = v_id;
        COMMIT;
        SELECT CONCAT('job ', v_id) AS job;
    END IF;
END

-- @setup [bloco]
CREATE PROCEDURE take_job_nowait()
BEGIN
    DECLARE v_id INT DEFAULT NULL;
    DECLARE v_started DATETIME(6) DEFAULT SYSDATE(6);
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    SELECT id INTO v_id FROM jobs WHERE status = 'pending' ORDER BY id LIMIT 1 FOR UPDATE NOWAIT;
    IF v_id IS NULL THEN
        ROLLBACK;
        SELECT 'empty' AS job;
    ELSE
        UPDATE jobs SET worker = CONNECTION_ID(), waited_ms = TIMESTAMPDIFF(MICROSECOND, v_started, SYSDATE(6)) DIV 1000
        WHERE id = v_id;
        DO SLEEP(0.2);
        UPDATE jobs SET status = 'done' WHERE id = v_id;
        COMMIT;
        SELECT CONCAT('job ', v_id) AS job;
    END IF;
END

-- @setup [bloco]
CREATE PROCEDURE take_job_skip_locked()
BEGIN
    DECLARE v_id INT DEFAULT NULL;
    DECLARE v_started DATETIME(6) DEFAULT SYSDATE(6);
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    SELECT id INTO v_id FROM jobs WHERE status = 'pending' ORDER BY id LIMIT 1 FOR UPDATE SKIP LOCKED;
    IF v_id IS NULL THEN
        ROLLBACK;
        SELECT 'empty' AS job;
    ELSE
        UPDATE jobs SET worker = CONNECTION_ID(), waited_ms = TIMESTAMPDIFF(MICROSECOND, v_started, SYSDATE(6)) DIV 1000
        WHERE id = v_id;
        DO SLEEP(0.2);
        UPDATE jobs SET status = 'done' WHERE id = v_id;
        COMMIT;
        SELECT CONCAT('job ', v_id) AS job;
    END IF;
END

-- @paralelo 4 [conta job 1 1, erro 1213]  FOR UPDATE: um processa o job 1; quem esperava é abortado por deadlock
CALL take_job_for_update();

-- @check [valor <4]  sobraram workers sem job, com jobs pendentes na fila
SELECT count(*) FROM jobs WHERE status = 'done';

-- @setup
UPDATE jobs SET status = 'pending', worker = NULL, waited_ms = NULL;

-- @paralelo 4 [conta job 1 1, erro 3572]  NOWAIT: um pega o job 1; quem esbarrou no lock falha
CALL take_job_nowait();

-- @check [valor <4]  sobraram workers sem job, com 7 jobs pendentes na fila
SELECT count(*) FROM jobs WHERE status = 'done';

-- @setup
UPDATE jobs SET status = 'pending', worker = NULL, waited_ms = NULL;

-- @paralelo 4 [ok 4, conta job 1 1, conta job 2 1, conta job 3 1, conta job 4 1]  SKIP LOCKED: um job para cada worker
CALL take_job_skip_locked();

-- @check [valor <100]  ninguém esperou lock
SELECT max(waited_ms) FROM jobs;

-- @check [valor 4]  quatro workers diferentes, quatro jobs
SELECT count(DISTINCT worker) FROM jobs WHERE status = 'done';
