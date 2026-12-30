-- Advisory locks · PostgreSQL · 01: pg_advisory_xact_lock
--
-- "Gerar o relatório do dia uma vez só." Não existe linha para travar
-- antes de o relatório existir; trava-se uma chave lógica. O lock de
-- transação (pg_advisory_xact_lock) vale até o fim da transação e é solto
-- sozinho, no COMMIT, no ROLLBACK ou no erro. Quem chega depois espera,
-- acorda, confere que o trabalho já foi feito e sai.
--
-- Rodar: tools/run src/race_conditions/advisory_locks/postgresql/01_xact_lock.sql

-- @setup
DROP TABLE IF EXISTS daily_reports;
CREATE TABLE daily_reports (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    day          date NOT NULL,
    generated_by text NOT NULL
);

-- @A [valor 0]  A trava a chave do relatório e confere: ainda não foi gerado
BEGIN;
SELECT pg_advisory_xact_lock(hashtext('report:2027-01-10'));
SELECT count(*) FROM daily_reports WHERE day = '2027-01-10';

-- @B [bloqueia, depois linhas 1]  B pede a mesma chave: espera
BEGIN;
SELECT pg_advisory_xact_lock(hashtext('report:2027-01-10'));

-- @check [linhas 2]  o lock aparece em pg_locks: um concedido, um esperando
SELECT locktype, mode, granted FROM pg_locks WHERE locktype = 'advisory' ORDER BY granted DESC;

-- @A  A gera o relatório e confirma: o COMMIT solta o lock, sem unlock
INSERT INTO daily_reports (day, generated_by) VALUES ('2027-01-10', 'A');
COMMIT;

-- @B [valor 1]  B acorda e confere: já existe. Não gera de novo
SELECT count(*) FROM daily_reports WHERE day = '2027-01-10';

-- @B
COMMIT;

-- @check [valor 0]  nenhum lock sobrou
SELECT count(*) FROM pg_locks WHERE locktype = 'advisory';

-- No caminho do erro o lock também some sozinho, antes até do ROLLBACK.
-- @A [erro 22012]
BEGIN;
SELECT pg_advisory_xact_lock(hashtext('report:2027-01-11'));
SELECT 1 / 0;

-- @B [valor True]  A ainda não mandou ROLLBACK e a chave já está livre
SELECT pg_try_advisory_xact_lock(hashtext('report:2027-01-11'));

-- @A
ROLLBACK;

-- 20 processos tentando gerar o relatório do dia 12: sem lock e com lock.
-- @setup
CREATE OR REPLACE FUNCTION generate_report_naive(p_day date) RETURNS text AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM daily_reports WHERE day = p_day) THEN
        RETURN 'already_done';
    END IF;
    PERFORM pg_sleep(0.1);  -- o trabalho caro de gerar o relatório
    INSERT INTO daily_reports (day, generated_by) VALUES (p_day, 'pid ' || pg_backend_pid());
    RETURN 'generated';
END;
$$ LANGUAGE plpgsql;
CREATE OR REPLACE FUNCTION generate_report_locked(p_day date) RETURNS text AS $$
BEGIN
    PERFORM pg_advisory_xact_lock(hashtext('report:' || p_day));
    IF EXISTS (SELECT 1 FROM daily_reports WHERE day = p_day) THEN
        RETURN 'already_done';
    END IF;
    PERFORM pg_sleep(0.1);
    INSERT INTO daily_reports (day, generated_by) VALUES (p_day, 'pid ' || pg_backend_pid());
    RETURN 'generated';
END;
$$ LANGUAGE plpgsql;

-- @paralelo 20 [conta generated >1]  sem lock: o relatório é gerado várias vezes
SELECT generate_report_naive('2027-01-12');

-- @paralelo 20 [conta generated 1, conta already_done 19]  com lock: uma vez
SELECT generate_report_locked('2027-01-13');

-- @check [valor 1]
SELECT count(*) FROM daily_reports WHERE day = '2027-01-13';
