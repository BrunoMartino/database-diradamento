-- SELECT FOR UPDATE · MySQL · 06: fila com claim por status
--
-- Outra forma de fila: em vez de segurar o lock durante o job, o worker
-- marca o job como seu numa transação curta e processa fora dela. O MySQL
-- não tem UPDATE ... RETURNING nem aceita subconsulta na mesma tabela do
-- UPDATE (erro 1093), então o claim é SELECT ... FOR UPDATE SKIP LOCKED
-- seguido de UPDATE, na mesma transação. A transação fica curta, mas o
-- banco já não sabe se o worker morreu: o job fica preso em 'processing'.
-- A saída é um prazo (lease) no próprio job e uma regra para retomar job
-- vencido.
--
-- Rodar: tools/run src/race_conditions/select_for_update/mysql/06_claim_by_status.sql

-- @setup
DROP TABLE IF EXISTS jobs;
CREATE TABLE jobs (
    id           INT AUTO_INCREMENT PRIMARY KEY,
    payload      VARCHAR(50) NOT NULL,
    status       VARCHAR(20) NOT NULL DEFAULT 'pending',
    worker       BIGINT,
    locked_until DATETIME(6),
    attempts     INT NOT NULL DEFAULT 0,
    KEY jobs_status_id (status, id)
) ENGINE = InnoDB;
INSERT INTO jobs (payload) VALUES ('job 1'), ('job 2'), ('job 3'), ('job 4'), ('job 5'), ('job 6'), ('job 7'), ('job 8');
DROP PROCEDURE IF EXISTS claim_job;

-- @A [erro 1093]  a forma de um comando só do PostgreSQL não existe aqui
UPDATE jobs SET status = 'processing'
WHERE id = (SELECT id FROM jobs WHERE status = 'pending' ORDER BY id LIMIT 1 FOR UPDATE SKIP LOCKED);

-- @setup [bloco]
CREATE PROCEDURE claim_job(IN p_worker BIGINT, IN p_lease_seconds INT)
BEGIN
    DECLARE v_id INT DEFAULT NULL;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    SELECT id INTO v_id FROM jobs
    WHERE status = 'pending'
       OR (status = 'processing' AND locked_until < SYSDATE(6))
    ORDER BY id LIMIT 1 FOR UPDATE SKIP LOCKED;
    IF v_id IS NOT NULL THEN
        UPDATE jobs
        SET status = 'processing', worker = p_worker,
            locked_until = SYSDATE(6) + INTERVAL p_lease_seconds SECOND, attempts = attempts + 1
        WHERE id = v_id;
    END IF;
    COMMIT;
    SELECT v_id AS id;
END

-- 8 workers, 8 jobs, uma transação curta por worker.
-- @paralelo 8 [ok 8, conta 1 1, conta 2 1, conta 3 1, conta 4 1, conta 5 1, conta 6 1, conta 7 1, conta 8 1]  cada job sai uma vez
CALL claim_job(CONNECTION_ID(), 30);

-- @check [valor 8]  oito workers diferentes
SELECT count(DISTINCT worker) FROM jobs WHERE status = 'processing';

-- @check [valor NULL]  fila vazia: o claim devolve NULL, e isso não é erro
CALL claim_job(99, 30);

-- O worker que morre.
-- @setup
UPDATE jobs SET status = 'pending', worker = NULL, locked_until = NULL, attempts = 0;

-- @A [valor 1]  o worker 1 pega o job 1 com 1 s de prazo... e morre
CALL claim_job(1, 1);

-- @B [valor 2]  dentro do prazo, o job 1 não é oferecido: o worker 2 recebe o job 2
CALL claim_job(2, 1);

-- @B [linhas 1]  o worker 2 termina o job dele; a conclusão confere que o job ainda é dele
UPDATE jobs SET status = 'done' WHERE id = 2 AND worker = 2 AND status = 'processing';

-- @C [valor 1]  vencido o prazo, o job 1 volta a ser oferecido: o worker 3 o retoma
DO SLEEP(1.1);
CALL claim_job(3, 1);

-- @A [linhas 0]  o worker 1 "ressuscita" e tenta concluir: 0 linhas, o job já não é dele
UPDATE jobs SET status = 'done' WHERE id = 1 AND worker = 1 AND status = 'processing';

-- @check [valor 2]  o job 1 foi entregue duas vezes: o processamento tem de ser idempotente
SELECT attempts FROM jobs WHERE id = 1;
