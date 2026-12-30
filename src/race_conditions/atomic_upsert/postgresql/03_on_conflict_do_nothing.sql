-- Upsert atômico · PostgreSQL · 03: UNIQUE + ON CONFLICT DO NOTHING
--
-- Prevenção de duplicidade deixando o banco arbitrar: a constraint UNIQUE
-- garante uma linha por chave, e ON CONFLICT DO NOTHING troca o erro 23505
-- por "0 linhas inseridas". Serve para cadastro idempotente (a mesma
-- inscrição chegando duas vezes, um webhook reenviado). Detalhe: no
-- conflito, RETURNING não devolve nada; para ter a linha que já existia é
-- preciso um SELECT em seguida.
--
-- Rodar: tools/run src/race_conditions/atomic_upsert/postgresql/03_on_conflict_do_nothing.sql

-- @setup
DROP TABLE IF EXISTS subscribers;
CREATE TABLE subscribers (
    id    bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    email text NOT NULL CONSTRAINT subscribers_email_key UNIQUE,
    name  text NOT NULL
);

-- @A [linhas 1]  primeira inscrição: entra e devolve o id
INSERT INTO subscribers (email, name) VALUES ('ana@example.com', 'Ana')
ON CONFLICT (email) DO NOTHING RETURNING id;

-- @B [linhas 0]  a mesma inscrição de novo: nenhum erro, nenhuma linha
INSERT INTO subscribers (email, name) VALUES ('ana@example.com', 'Ana Maria')
ON CONFLICT (email) DO NOTHING RETURNING id;

-- @B [valor Ana]  a linha original não foi tocada; para obtê-la, SELECT
SELECT name FROM subscribers WHERE email = 'ana@example.com';

-- @B [erro 23505]  sem ON CONFLICT, o mesmo INSERT é o erro de chave duplicada
INSERT INTO subscribers (email, name) VALUES ('ana@example.com', 'Ana Maria');

-- 20 requisições simultâneas com a mesma inscrição.
-- @paralelo 20 [ok 20, afetadas 1]  nenhum erro, uma linha inserida no total
INSERT INTO subscribers (email, name) VALUES ('bia@example.com', 'Bia')
ON CONFLICT (email) DO NOTHING;

-- @check [valor 1]
SELECT count(*) FROM subscribers WHERE email = 'bia@example.com';
