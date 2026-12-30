-- Advisory locks · MySQL · 01: GET_LOCK
--
-- "Gerar o relatório do dia uma vez só." O lock por chave lógica do MySQL
-- é GET_LOCK(nome, timeout): devolve 1 se pegou e 0 se o prazo (em
-- segundos) acabou antes; não lança erro. Ele é da sessão: COMMIT e
-- ROLLBACK não soltam, só RELEASE_LOCK ou o fim da conexão. Não existe
-- versão "de transação" como o pg_advisory_xact_lock.
--
-- Rodar: tools/run src/race_conditions/advisory_locks/mysql/01_get_lock.sql

-- @setup
DROP TABLE IF EXISTS daily_reports;
CREATE TABLE daily_reports (
    id           BIGINT AUTO_INCREMENT PRIMARY KEY,
    day          DATE NOT NULL,
    generated_by VARCHAR(50) NOT NULL
) ENGINE = InnoDB;

-- @A [valor 1]  A pega a chave do relatório (1 = conseguiu)
SELECT GET_LOCK('report:2027-01-10', 10);

-- @A [valor 0]  e confere: ainda não foi gerado
START TRANSACTION;
SELECT count(*) FROM daily_reports WHERE day = '2027-01-10';

-- @B [bloqueia, depois valor 1]  B pede a mesma chave: espera até 10 s
SELECT GET_LOCK('report:2027-01-10', 10);

-- @check [linhas 2]  o lock aparece em performance_schema.metadata_locks: um concedido, um esperando
SELECT object_name, lock_type, lock_status FROM performance_schema.metadata_locks
WHERE object_type = 'USER LEVEL LOCK' ORDER BY lock_status;

-- @A  A gera o relatório e confirma: o COMMIT não solta o lock
INSERT INTO daily_reports (day, generated_by) VALUES ('2027-01-10', 'A');
COMMIT;

-- @A [valor 1]  só o RELEASE_LOCK acorda B
SELECT RELEASE_LOCK('report:2027-01-10');

-- @B [valor 1]  B confere: já existe. Não gera de novo
SELECT count(*) FROM daily_reports WHERE day = '2027-01-10';

-- @B [valor 1]
SELECT RELEASE_LOCK('report:2027-01-10');

-- O prazo: quando acaba, GET_LOCK devolve 0. Não é erro, a aplicação tem de olhar o valor.
-- @A [valor 1]
SELECT GET_LOCK('report:2027-01-11', 10);

-- @B [bloqueia, depois valor 0]  espera 1 s e volta com 0
SELECT GET_LOCK('report:2027-01-11', 1);

-- @A [valor 1]
SELECT RELEASE_LOCK('report:2027-01-11');

-- 20 processos tentando gerar o relatório do dia 12: sem lock e com lock.
-- @setup
DROP PROCEDURE IF EXISTS generate_report_naive;
DROP PROCEDURE IF EXISTS generate_report_locked;

-- @setup [bloco]
CREATE PROCEDURE generate_report_naive(IN p_day DATE)
BEGIN
    DECLARE v_count INT;
    SELECT count(*) INTO v_count FROM daily_reports WHERE day = p_day;
    IF v_count > 0 THEN
        SELECT 'already_done' AS result;
    ELSE
        DO SLEEP(0.1);  -- o trabalho caro de gerar o relatório
        INSERT INTO daily_reports (day, generated_by) VALUES (p_day, CONCAT('conn ', CONNECTION_ID()));
        SELECT 'generated' AS result;
    END IF;
END

-- @setup [bloco]
CREATE PROCEDURE generate_report_locked(IN p_day DATE)
BEGIN
    DECLARE v_count INT;
    DECLARE v_lock VARCHAR(64) DEFAULT CONCAT('report:', p_day);
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN DO RELEASE_LOCK(v_lock); RESIGNAL; END;
    IF GET_LOCK(v_lock, 10) IS NOT TRUE THEN
        SELECT 'timeout' AS result;  -- 0 = prazo esgotado, NULL = erro: nos dois casos o lock não é nosso
    ELSE
        SELECT count(*) INTO v_count FROM daily_reports WHERE day = p_day;
        IF v_count > 0 THEN
            SELECT 'already_done' AS result;
        ELSE
            DO SLEEP(0.1);
            INSERT INTO daily_reports (day, generated_by) VALUES (p_day, CONCAT('conn ', CONNECTION_ID()));
            SELECT 'generated' AS result;
        END IF;
        DO RELEASE_LOCK(v_lock);  -- em todo caminho, inclusive o do erro (handler acima)
    END IF;
END

-- @paralelo 20 [conta generated >1]  sem lock: o relatório é gerado várias vezes
CALL generate_report_naive('2027-01-12');

-- @paralelo 20 [conta generated 1, conta already_done 19]  com lock: uma vez
CALL generate_report_locked('2027-01-13');

-- @check [valor 1]
SELECT count(*) FROM daily_reports WHERE day = '2027-01-13';

-- @check [valor 0]  nenhum lock esquecido
SELECT count(*) FROM performance_schema.metadata_locks WHERE object_type = 'USER LEVEL LOCK';
