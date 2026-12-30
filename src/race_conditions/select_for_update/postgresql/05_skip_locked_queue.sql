-- SELECT FOR UPDATE · PostgreSQL · 05: fila de jobs, FOR UPDATE × NOWAIT × SKIP LOCKED
--
-- Vários workers rodam a mesma consulta de "pegar o próximo job" e seguram
-- o lock enquanto processam (200 ms por job).
--   FOR UPDATE              todos disputam o mesmo job: formam fila
--   FOR UPDATE NOWAIT       um pega; os outros recebem 55P03 em vez de pegar outro
--   FOR UPDATE SKIP LOCKED  cada worker pula as linhas travadas e pega um job diferente
-- Nenhum job é pego duas vezes em nenhum dos três; o que muda é a espera.
--
-- Rodar: tools/run src/race_conditions/select_for_update/postgresql/05_skip_locked_queue.sql

-- @setup
DROP TABLE IF EXISTS jobs;
CREATE TABLE jobs (
    id        int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    payload   text NOT NULL,
    status    text NOT NULL DEFAULT 'pending',
    worker    int,
    waited_ms int
);
INSERT INTO jobs (payload) SELECT 'job ' || n FROM generate_series(1, 8) AS n;

-- @A [valor 1]  A pega o próximo job e fica com a linha travada enquanto trabalha
BEGIN;
SELECT id FROM jobs WHERE status = 'pending' ORDER BY id LIMIT 1 FOR UPDATE SKIP LOCKED;

-- @B [valor 2]  B roda a mesma consulta: pula o job 1 e recebe o 2, sem esperar
BEGIN;
SELECT id FROM jobs WHERE status = 'pending' ORDER BY id LIMIT 1 FOR UPDATE SKIP LOCKED;

-- @C [bloqueia, depois valor 3]  C sem SKIP LOCKED: para no job 1 e espera A
BEGIN;
SELECT id FROM jobs WHERE status = 'pending' ORDER BY id LIMIT 1 FOR UPDATE;

-- @A  A termina o job 1. C acorda, vê que o 1 saiu da condição, esbarra no 2 (de B) e espera de novo
UPDATE jobs SET status = 'done' WHERE id = 1;
COMMIT;

-- @B  B termina o job 2; só agora C recebe uma linha, o job 3
UPDATE jobs SET status = 'done' WHERE id = 2;
COMMIT;

-- @C  C desiste (um worker que cai): o ROLLBACK devolve o job 3 à fila
ROLLBACK;

-- @check [valor 3]  o job 3 continua pendente e é o próximo
SELECT id FROM jobs WHERE status = 'pending' ORDER BY id LIMIT 1;

-- Agora com 4 workers ao mesmo tempo. Cada função pega um job com uma
-- cláusula diferente, "processa" por 200 ms com a linha travada e anota
-- quanto tempo esperou pelo lock.
-- @setup
CREATE OR REPLACE FUNCTION take_job(p_clause text) RETURNS text AS $$
DECLARE
    v_id      int;
    v_started timestamptz := clock_timestamp();
BEGIN
    EXECUTE 'SELECT id FROM jobs WHERE status = ''pending'' ORDER BY id LIMIT 1 ' || p_clause INTO v_id;
    IF v_id IS NULL THEN
        RETURN 'empty';
    END IF;
    PERFORM pg_sleep(0.2);  -- o worker processando o job, com a linha travada
    UPDATE jobs
    SET status = 'done', worker = pg_backend_pid(),
        waited_ms = extract(milliseconds FROM clock_timestamp() - v_started)::int - 200
    WHERE id = v_id;
    RETURN 'job ' || v_id;
END;
$$ LANGUAGE plpgsql;
UPDATE jobs SET status = 'pending', worker = NULL, waited_ms = NULL;

-- @paralelo 4 [ok 4, conta job 1 1, conta job 2 1, conta job 3 1, conta job 4 1]  FOR UPDATE: certo, mas em fila
SELECT take_job('FOR UPDATE');

-- @check [valor >400]  o último da fila esperou os três anteriores (uns 600 ms)
SELECT max(waited_ms) FROM jobs;

-- @setup
UPDATE jobs SET status = 'pending', worker = NULL, waited_ms = NULL;

-- @paralelo 4 [conta job 1 1, erro 55P03]  NOWAIT: um pega o job 1; quem esbarrou no lock falha
SELECT take_job('FOR UPDATE NOWAIT');

-- @check [valor <4]  sobraram workers sem job, com 7 jobs pendentes na fila
SELECT count(*) FROM jobs WHERE status = 'done';

-- @setup
UPDATE jobs SET status = 'pending', worker = NULL, waited_ms = NULL;

-- @paralelo 4 [ok 4, conta job 1 1, conta job 2 1, conta job 3 1, conta job 4 1]  SKIP LOCKED: um job para cada worker
SELECT take_job('FOR UPDATE SKIP LOCKED');

-- @check [valor <100]  ninguém esperou lock
SELECT max(waited_ms) FROM jobs;

-- @check [valor 4]  quatro workers diferentes, quatro jobs
SELECT count(DISTINCT worker) FROM jobs WHERE status = 'done';
