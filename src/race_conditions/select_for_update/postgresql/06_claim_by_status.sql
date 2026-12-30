-- SELECT FOR UPDATE · PostgreSQL · 06: fila com claim por status
--
-- Outra forma de fila: em vez de segurar o lock durante o job, o worker
-- marca o job como seu num comando só (UPDATE ... WHERE id = (SELECT ...
-- FOR UPDATE SKIP LOCKED) RETURNING) e processa fora da transação. A
-- transação fica curta, mas o banco já não sabe se o worker morreu: o job
-- fica preso em 'processing'. A saída é um prazo (lease) no próprio job e
-- uma regra para retomar job vencido.
--
-- Rodar: tools/run src/race_conditions/select_for_update/postgresql/06_claim_by_status.sql

-- @setup
DROP TABLE IF EXISTS jobs;
CREATE TABLE jobs (
    id           int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    payload      text NOT NULL,
    status       text NOT NULL DEFAULT 'pending',
    worker       int,
    locked_until timestamptz,
    attempts     int NOT NULL DEFAULT 0
);
INSERT INTO jobs (payload) SELECT 'job ' || n FROM generate_series(1, 8) AS n;

-- 8 workers, 8 jobs, um comando por worker.
-- @paralelo 8 [ok 8, conta 1 1, conta 2 1, conta 3 1, conta 4 1, conta 5 1, conta 6 1, conta 7 1, conta 8 1]  cada job sai uma vez
UPDATE jobs SET status = 'processing', worker = pg_backend_pid()
WHERE id = (SELECT id FROM jobs WHERE status = 'pending'
            ORDER BY id LIMIT 1 FOR UPDATE SKIP LOCKED)
RETURNING id;

-- @check [valor 8]  oito workers diferentes
SELECT count(DISTINCT worker) FROM jobs WHERE status = 'processing';

-- @check [linhas 0]  fila vazia: o claim não devolve linha, e isso não é erro
UPDATE jobs SET status = 'processing', worker = pg_backend_pid()
WHERE id = (SELECT id FROM jobs WHERE status = 'pending'
            ORDER BY id LIMIT 1 FOR UPDATE SKIP LOCKED)
RETURNING id;

-- O worker que morre. O claim passa a gravar um prazo, e a condição aceita
-- job pendente OU job em processamento com o prazo vencido.
-- @setup
UPDATE jobs SET status = 'pending', worker = NULL, locked_until = NULL, attempts = 0;
CREATE OR REPLACE FUNCTION claim_job(p_worker int, p_lease interval) RETURNS int AS $$
    UPDATE jobs
    SET status = 'processing', worker = p_worker,
        locked_until = clock_timestamp() + p_lease, attempts = attempts + 1
    WHERE id = (SELECT id FROM jobs
                WHERE status = 'pending'
                   OR (status = 'processing' AND locked_until < clock_timestamp())
                ORDER BY id LIMIT 1 FOR UPDATE SKIP LOCKED)
    RETURNING id;
$$ LANGUAGE sql;

-- @A [valor 1]  o worker 1 pega o job 1 com 1 s de prazo... e morre
SELECT claim_job(1, '1 second');

-- @B [valor 2]  dentro do prazo, o job 1 não é oferecido: o worker 2 recebe o job 2
SELECT claim_job(2, '1 second');

-- @B [linhas 1]  o worker 2 termina o job dele; a conclusão confere que o job ainda é dele
UPDATE jobs SET status = 'done' WHERE id = 2 AND worker = 2 AND status = 'processing';

-- @C [valor 1]  vencido o prazo, o job 1 volta a ser oferecido: o worker 3 o retoma
SELECT pg_sleep(1.1);
SELECT claim_job(3, '1 second');

-- @A [linhas 0]  o worker 1 "ressuscita" e tenta concluir: 0 linhas, o job já não é dele
UPDATE jobs SET status = 'done' WHERE id = 1 AND worker = 1 AND status = 'processing';

-- @check [valor 2]  o job 1 foi entregue duas vezes: o processamento tem de ser idempotente
SELECT attempts FROM jobs WHERE id = 1;
