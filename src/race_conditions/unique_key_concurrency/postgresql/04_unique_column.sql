-- Chave única e concorrência · PostgreSQL · 04: vale para qualquer UNIQUE, não só para a PK
--
-- A chave primária aqui é gerada pelo banco e nunca colide; a disputa é
-- pelo e-mail, protegido por uma constraint UNIQUE. 20 conexões cadastram
-- o mesmo e-mail no mesmo instante: uma vence, 19 recebem 23505. Quem não
-- quer tratar erro usa ON CONFLICT DO NOTHING: as 20 terminam sem erro e
-- só uma linha é afetada.
--
-- Rodar: tools/run src/race_conditions/unique_key_concurrency/postgresql/04_unique_column.sql

-- @setup
DROP TABLE IF EXISTS signups;
CREATE TABLE signups (
    id    int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    email text NOT NULL UNIQUE
);

-- @paralelo 20 [ok 1, erro 23505]  um cadastro, 19 erros de chave duplicada
INSERT INTO signups (email) VALUES ('ana@example.com');

-- @check [valor 1]
SELECT count(*) FROM signups WHERE email = 'ana@example.com';

-- @paralelo 20 [ok 20, afetadas 1]  sem erro: quem perde afeta 0 linhas
INSERT INTO signups (email) VALUES ('bia@example.com') ON CONFLICT (email) DO NOTHING;

-- @check [valor 1]
SELECT count(*) FROM signups WHERE email = 'bia@example.com';
