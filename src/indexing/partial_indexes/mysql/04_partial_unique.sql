-- Índices parciais · MySQL · 04: unicidade só dentro da condição
--
-- Aqui a alternativa do MySQL entrega o mesmo resultado do índice único
-- parcial. Um índice único aceita vários NULL; então um índice funcional
-- único sobre uma expressão que vale NULL fora da condição só barra
-- repetição entre as linhas de dentro. Exemplo: e-mail único entre as
-- contas vivas (deleted_at IS NULL).
-- Uma sessão só, em formato de cenário porque o erro faz parte da lição.
--
-- Rodar: tools/run src/indexing/partial_indexes/mysql/04_partial_unique.sql

-- @setup
DROP TABLE IF EXISTS pi_accounts;
CREATE TABLE pi_accounts (
    id         INT          PRIMARY KEY AUTO_INCREMENT,
    email      VARCHAR(100) NOT NULL,
    deleted_at DATETIME     NULL
) ENGINE = InnoDB;
CREATE UNIQUE INDEX pi_accounts_email_live ON pi_accounts ((IF(deleted_at IS NULL, email, NULL)));
INSERT INTO pi_accounts (email) VALUES ('ana@example.com');

-- @A [erro 1062]  segunda conta viva com o mesmo e-mail: o índice barra
INSERT INTO pi_accounts (email) VALUES ('ana@example.com');

-- @A [linhas 1]  a conta 1 é apagada de forma lógica: a expressão passa a valer NULL
UPDATE pi_accounts SET deleted_at = NOW() WHERE id = 1;

-- @A [linhas 1]  o e-mail fica livre para uma conta nova
INSERT INTO pi_accounts (email) VALUES ('ana@example.com');

-- @A [linhas 1]  a conta nova também é apagada
UPDATE pi_accounts SET deleted_at = NOW() WHERE email = 'ana@example.com' AND deleted_at IS NULL;

-- @A [valor 2]  duas contas apagadas com o mesmo e-mail: NULL não conta para a unicidade
SELECT COUNT(*) FROM pi_accounts WHERE email = 'ana@example.com' AND deleted_at IS NOT NULL;

-- @A [linhas 1]  uma terceira conta viva entra
INSERT INTO pi_accounts (email) VALUES ('ana@example.com');

-- @A [erro 1062]  restaurar uma apagada faria duas vivas: o UPDATE também é barrado
UPDATE pi_accounts SET deleted_at = NULL WHERE id = 1;
