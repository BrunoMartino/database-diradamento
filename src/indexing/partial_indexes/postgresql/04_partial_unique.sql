-- Índices parciais · PostgreSQL · 04: unicidade só dentro da condição
--
-- Um índice único parcial garante a regra só para as linhas que entram
-- nele. Aqui: e-mail único entre as contas vivas (deleted_at IS NULL);
-- contas apagadas de forma lógica saem do índice e podem repetir o e-mail.
-- Uma sessão só, em formato de cenário porque o erro faz parte da lição.
--
-- Rodar: tools/run src/indexing/partial_indexes/postgresql/04_partial_unique.sql

-- @setup
DROP TABLE IF EXISTS pi_accounts;
CREATE TABLE pi_accounts (
    id         int  GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    email      text NOT NULL,
    deleted_at timestamptz
);
CREATE UNIQUE INDEX pi_accounts_email_live ON pi_accounts (email) WHERE deleted_at IS NULL;
INSERT INTO pi_accounts (email) VALUES ('ana@example.com');

-- @A [erro 23505]  segunda conta viva com o mesmo e-mail: o índice barra
INSERT INTO pi_accounts (email) VALUES ('ana@example.com');

-- @A [linhas 1]  a conta 1 é apagada de forma lógica: sai da condição do índice
UPDATE pi_accounts SET deleted_at = now() WHERE id = 1;

-- @A [linhas 1]  o e-mail fica livre para uma conta nova
INSERT INTO pi_accounts (email) VALUES ('ana@example.com');

-- @A [linhas 1]  a conta nova também é apagada
UPDATE pi_accounts SET deleted_at = now() WHERE email = 'ana@example.com' AND deleted_at IS NULL;

-- @A [valor 2]  duas contas apagadas com o mesmo e-mail: fora do índice não há unicidade
SELECT count(*) FROM pi_accounts WHERE email = 'ana@example.com' AND deleted_at IS NOT NULL;

-- @A [linhas 1]  uma terceira conta viva entra
INSERT INTO pi_accounts (email) VALUES ('ana@example.com');

-- @A [erro 23505]  restaurar uma apagada faria duas vivas: o UPDATE também é barrado
UPDATE pi_accounts SET deleted_at = NULL WHERE id = 1;
