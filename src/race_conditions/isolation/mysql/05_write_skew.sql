-- Isolamento · MySQL · 05: write skew
--
-- Write skew: duas transações leem o mesmo conjunto de linhas, cada uma
-- decide com base nele e grava numa linha DIFERENTE. Nenhuma sobrescreve a
-- outra, mas juntas elas quebram uma regra que cada uma, sozinha,
-- respeitava. Aqui a regra é "pelo menos um médico de plantão": ana e bia
-- estão de plantão, as duas pedem para sair ao mesmo tempo, cada uma
-- confere que há 2 de plantão e sai. REPEATABLE READ deixa passar. Em
-- SERIALIZABLE a conferência deixa lock compartilhado nas linhas, as duas
-- escritas se esperam e o InnoDB aborta uma com deadlock (1213).
--
-- Rodar: tools/run src/race_conditions/isolation/mysql/05_write_skew.sql

-- @setup
DROP TABLE IF EXISTS oncall_doctors;
CREATE TABLE oncall_doctors (
    doctor  VARCHAR(50) PRIMARY KEY,
    on_call BOOLEAN NOT NULL
) ENGINE = InnoDB;
INSERT INTO oncall_doctors (doctor, on_call) VALUES ('ana', true), ('bia', true);

-- REPEATABLE READ: acontece.
-- @A [valor 2]  ana confere: há 2 de plantão, ela pode sair
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
START TRANSACTION;
SELECT count(*) FROM oncall_doctors WHERE on_call;

-- @B [valor 2]  bia confere a mesma coisa
SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
START TRANSACTION;
SELECT count(*) FROM oncall_doctors WHERE on_call;

-- @A [linhas 1]  ana sai do plantão
UPDATE oncall_doctors SET on_call = false WHERE doctor = 'ana';

-- @B [linhas 1]  bia sai do plantão: linha diferente, ninguém espera
UPDATE oncall_doctors SET on_call = false WHERE doctor = 'bia';

-- @A
COMMIT;

-- @B  nenhum erro: as duas escritas não colidiram
COMMIT;

-- @check [valor 0]  ninguém de plantão: a regra foi quebrada sem erro nenhum
SELECT count(*) FROM oncall_doctors WHERE on_call;

-- SERIALIZABLE: lock na leitura, deadlock na escrita.
-- @setup
UPDATE oncall_doctors SET on_call = true;

-- @A [valor 2]  a conferência de ana deixa lock compartilhado nas linhas lidas
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
START TRANSACTION;
SELECT count(*) FROM oncall_doctors WHERE on_call;

-- @B [valor 2]  a de bia também
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
START TRANSACTION;
SELECT count(*) FROM oncall_doctors WHERE on_call;

-- @A [bloqueia, depois linhas 1]  para sair, ana precisa que bia solte o lock compartilhado
UPDATE oncall_doctors SET on_call = false WHERE doctor = 'ana';

-- @B [erro 1213]  bia pede o mesmo: ciclo de espera, o InnoDB aborta bia
UPDATE oncall_doctors SET on_call = false WHERE doctor = 'bia';

-- @A
COMMIT;

-- @B [valor 1]  na nova tentativa bia vê que só ela está de plantão e não sai
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
START TRANSACTION;
SELECT count(*) FROM oncall_doctors WHERE on_call;

-- @B
COMMIT;

-- @check [valor 1]  a regra continua valendo
SELECT count(*) FROM oncall_doctors WHERE on_call;
