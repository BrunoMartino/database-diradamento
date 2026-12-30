-- Indexação no PostgreSQL · PostgreSQL · 00: carga
--
-- Cria pgidx_users com 1 milhão de linhas e três índices (PK, email e
-- created_at). É a tabela que o exemplo 02 lê; os exemplos 01, 03, 04 e 05
-- criam as próprias tabelas, menores. Leva poucos segundos.
--
-- As extensões são as que os exemplos usam para olhar por dentro:
--   pageinspect    conteúdo das páginas do heap e dos índices
--   pg_visibility  visibility map (quais páginas do heap são all-visible)
--   pg_walinspect  registros de WAL que um comando gerou
--   pgstattuple    versões vivas e mortas dentro de uma tabela
--
-- Rodar: tools/run src/indexing/postgres_indexing/postgresql/00_setup.sql

CREATE EXTENSION IF NOT EXISTS pageinspect;
CREATE EXTENSION IF NOT EXISTS pg_visibility;
CREATE EXTENSION IF NOT EXISTS pg_walinspect;
CREATE EXTENSION IF NOT EXISTS pgstattuple;

DROP TABLE IF EXISTS pgidx_users;
CREATE TABLE pgidx_users (
    id          bigint      PRIMARY KEY,
    email       text        NOT NULL,
    created_at  timestamptz NOT NULL,
    name        text        NOT NULL,
    login_count int         NOT NULL DEFAULT 0
);

-- created_at fica espalhado ao longo de 2024, sem relação com a ordem dos ids:
-- as linhas de um mesmo dia caem em páginas diferentes do heap.
INSERT INTO pgidx_users (id, email, created_at, name)
SELECT n,
       'user' || lpad(n::text, 7, '0') || '@example.com',
       timestamptz '2024-01-01 00:00:00+00' + ((n::bigint * 7919) % 31536000) * interval '1 second',
       'User ' || n
FROM generate_series(1, 1000000) AS n;

CREATE INDEX pgidx_users_email      ON pgidx_users (email);
CREATE INDEX pgidx_users_created_at ON pgidx_users (created_at);

-- O VACUUM marca todas as páginas como all-visible no visibility map; sem
-- isso o index-only scan do exemplo 02 teria de visitar o heap.
VACUUM (ANALYZE) pgidx_users;

SELECT c.relname                                  AS relation,
       c.relpages                                 AS pages,
       pg_size_pretty(pg_relation_size(c.oid))    AS size
FROM pg_class AS c
WHERE c.relname LIKE 'pgidx_users%'
ORDER BY c.relname;
