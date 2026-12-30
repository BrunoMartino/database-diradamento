-- Upsert atômico · MySQL · 03: UNIQUE + "não faça nada se já existe"
--
-- Prevenção de duplicidade deixando o banco arbitrar. O MySQL não tem
-- ON CONFLICT DO NOTHING; há duas formas:
--   INSERT IGNORE                          troca o erro 1062 por um aviso
--   ON DUPLICATE KEY UPDATE col = col      uma atualização que não muda nada
-- A primeira é a mais comum e a mais perigosa: IGNORE rebaixa a aviso
-- também outros erros de dados, como NULL em coluna NOT NULL, e grava a
-- linha com um valor padrão.
--
-- Rodar: tools/run src/race_conditions/atomic_upsert/mysql/03_insert_ignore.sql

-- @setup
DROP TABLE IF EXISTS subscribers;
CREATE TABLE subscribers (
    id    BIGINT AUTO_INCREMENT PRIMARY KEY,
    email VARCHAR(100) NOT NULL,
    name  VARCHAR(50) NOT NULL,
    UNIQUE KEY subscribers_email_key (email)
) ENGINE = InnoDB;

-- @A [linhas 1]  primeira inscrição: entra
INSERT IGNORE INTO subscribers (email, name) VALUES ('ana@example.com', 'Ana');

-- @B [linhas 0]  a mesma inscrição de novo: nenhum erro, nenhuma linha
INSERT IGNORE INTO subscribers (email, name) VALUES ('ana@example.com', 'Ana Maria');

-- @B [valor Warning]  o erro 1062 virou aviso
SHOW WARNINGS;

-- @B [valor Ana]  a linha original não foi tocada
SELECT name FROM subscribers WHERE email = 'ana@example.com';

-- @B [erro 1062]  sem IGNORE, o mesmo INSERT é o erro de chave duplicada
INSERT INTO subscribers (email, name) VALUES ('ana@example.com', 'Ana Maria');

-- @B [linhas 0]  a forma sem IGNORE: atualiza a coluna com o próprio valor
INSERT INTO subscribers (email, name) VALUES ('ana@example.com', 'Ana Maria')
ON DUPLICATE KEY UPDATE email = email;

-- A armadilha do IGNORE: um erro que não é de duplicidade também some.
-- @A [erro 1048]  sem IGNORE: name não pode ser NULL
INSERT INTO subscribers (email, name) VALUES ('caio@example.com', NULL);

-- @A [linhas 1]  com IGNORE: a linha entra
INSERT IGNORE INTO subscribers (email, name) VALUES ('caio@example.com', NULL);

-- @A [valor 0]  com name vazio (comprimento 0)
SELECT length(name) FROM subscribers WHERE email = 'caio@example.com';

-- 20 requisições simultâneas com a mesma inscrição.
-- @paralelo 20 [ok 20, afetadas 1]  nenhum erro, uma linha inserida no total
INSERT IGNORE INTO subscribers (email, name) VALUES ('bia@example.com', 'Bia');

-- @check [valor 1]
SELECT count(*) FROM subscribers WHERE email = 'bia@example.com';

-- @paralelo 20 [ok 20, afetadas 1]  o mesmo com ON DUPLICATE KEY UPDATE email = email
INSERT INTO subscribers (email, name) VALUES ('duda@example.com', 'Duda')
ON DUPLICATE KEY UPDATE email = email;

-- @check [valor 1]
SELECT count(*) FROM subscribers WHERE email = 'duda@example.com';
