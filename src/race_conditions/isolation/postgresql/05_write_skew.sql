-- Isolamento · PostgreSQL · 05: write skew
--
-- Write skew: duas transações leem o mesmo conjunto de linhas, cada uma
-- decide com base nele e grava numa linha DIFERENTE. Nenhuma sobrescreve a
-- outra, então não é lost update, mas juntas elas quebram uma regra que
-- cada uma, sozinha, respeitava. Aqui a regra é "pelo menos um médico de
-- plantão": ana e bia estão de plantão, as duas pedem para sair ao mesmo
-- tempo, cada uma confere que há 2 de plantão e sai. REPEATABLE READ deixa
-- passar; SERIALIZABLE aborta uma das duas com 40001.
--
-- Rodar: tools/run src/race_conditions/isolation/postgresql/05_write_skew.sql

-- @setup
DROP TABLE IF EXISTS oncall_doctors;
CREATE TABLE oncall_doctors (
    doctor  text    PRIMARY KEY,
    on_call boolean NOT NULL
);
INSERT INTO oncall_doctors (doctor, on_call) VALUES ('ana', true), ('bia', true);

-- REPEATABLE READ: acontece.
-- @A [valor 2]  ana confere: há 2 de plantão, ela pode sair
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT count(*) FROM oncall_doctors WHERE on_call;

-- @B [valor 2]  bia confere a mesma coisa
BEGIN ISOLATION LEVEL REPEATABLE READ;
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

-- SERIALIZABLE: o banco detecta.
-- @setup
UPDATE oncall_doctors SET on_call = true;

-- @A [valor 2]
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT count(*) FROM oncall_doctors WHERE on_call;

-- @B [valor 2]
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT count(*) FROM oncall_doctors WHERE on_call;

-- @A [linhas 1]
UPDATE oncall_doctors SET on_call = false WHERE doctor = 'ana';

-- @B [linhas 1]  ainda sem espera e sem erro
UPDATE oncall_doctors SET on_call = false WHERE doctor = 'bia';

-- @A
COMMIT;

-- @B [erro 40001]  o COMMIT de bia é recusado: repetir a transação
COMMIT;

-- @B [valor 1]  na nova tentativa bia vê que só ela está de plantão e não sai
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT count(*) FROM oncall_doctors WHERE on_call;

-- @B
COMMIT;

-- @check [valor 1]  a regra continua valendo
SELECT count(*) FROM oncall_doctors WHERE on_call;
