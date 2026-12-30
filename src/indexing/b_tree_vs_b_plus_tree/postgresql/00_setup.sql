-- B-tree vs. B+ tree · PostgreSQL · 00: carga dos dados
--
-- Cria as tabelas que os exemplos 01 a 05 pressupõem e as funções de apoio.
-- São 13 milhões de linhas e 7 índices: levou de 45 a 80 segundos com a máquina carregada.
--
--   bpt_1m    1 milhão de linhas, índice em id
--   bpt_cover as mesmas linhas, índice em id INCLUDE (payload)
--   bpt_10m   10 milhões de linhas, índice em id
--   bpt_keys  1 milhão de linhas, a mesma chave em quatro larguras
--
-- Rodar: tools/run src/indexing/b_tree_vs_b_plus_tree/postgresql/00_setup.sql

SET client_min_messages = warning;

-- pageinspect lê páginas de índice; pgstattuple resume um índice inteiro.
CREATE EXTENSION IF NOT EXISTS pageinspect;
CREATE EXTENSION IF NOT EXISTS pgstattuple;

DROP TABLE IF EXISTS bpt_1m, bpt_cover, bpt_10m, bpt_keys;

CREATE TABLE bpt_1m (id bigint NOT NULL, payload text NOT NULL);
INSERT INTO bpt_1m SELECT g, md5(g::text) FROM generate_series(1, 1000000) g;
CREATE INDEX bpt_1m_id ON bpt_1m (id);

-- Índice que carrega uma coluna a mais só nas folhas (INCLUDE). Fica em outra
-- tabela para o planner não escolher este índice nas consultas de bpt_1m.
CREATE TABLE bpt_cover (id bigint NOT NULL, payload text NOT NULL);
INSERT INTO bpt_cover SELECT id, payload FROM bpt_1m;
CREATE INDEX bpt_cover_id_incl ON bpt_cover (id) INCLUDE (payload);

CREATE TABLE bpt_10m (id bigint NOT NULL);
INSERT INTO bpt_10m SELECT g FROM generate_series(1, 10000000) g;
CREATE INDEX bpt_10m_id ON bpt_10m (id);

-- A mesma chave em quatro larguras: 8 bytes, 16 bytes, 36 caracteres e 192 caracteres.
CREATE TABLE bpt_keys (
    k_bigint    bigint NOT NULL,
    k_uuid      uuid   NOT NULL,
    k_uuid_text text   NOT NULL,
    k_long      text   NOT NULL
);
INSERT INTO bpt_keys
SELECT g, md5(g::text)::uuid, md5(g::text)::uuid::text, repeat(md5(g::text), 6)
FROM generate_series(1, 1000000) g;
CREATE INDEX bpt_keys_bigint    ON bpt_keys (k_bigint);
CREATE INDEX bpt_keys_uuid      ON bpt_keys (k_uuid);
CREATE INDEX bpt_keys_uuid_text ON bpt_keys (k_uuid_text);
CREATE INDEX bpt_keys_long      ON bpt_keys (k_long);

-- O VACUUM preenche o mapa de visibilidade: sem ele o index-only scan dos
-- exemplos visitaria o heap e a contagem de páginas misturaria as duas coisas.
-- Feito nas quatro tabelas, o autovacuum não tem o que fazer nelas depois.
VACUUM (ANALYZE) bpt_1m;
VACUUM (ANALYZE) bpt_cover;
VACUUM (ANALYZE) bpt_10m;
VACUUM (ANALYZE) bpt_keys;

-- O pageinspect mostra a chave em bytes ("6f 01 00 00 00 00 00 00"). Esta função
-- devolve o bigint correspondente: são 8 bytes em ordem little-endian, então ela
-- os junta de trás para a frente. Para item sem chave devolve NULL.
CREATE OR REPLACE FUNCTION bpt_key(data text) RETURNS bigint LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE WHEN length(data) = 23
           THEN ('x' || substr(data, 22, 2) || substr(data, 19, 2) || substr(data, 16, 2) || substr(data, 13, 2)
                     || substr(data, 10, 2) || substr(data, 7, 2) || substr(data, 4, 2) || substr(data, 1, 2))::bit(64)::bigint
           END;
$$;

-- Quantas páginas (buffers) uma consulta tocou, segundo o EXPLAIN (ANALYZE, BUFFERS).
CREATE OR REPLACE FUNCTION bpt_buffers(query text) RETURNS int LANGUAGE plpgsql AS $$
DECLARE
    plan json;
BEGIN
    EXECUTE 'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) ' || query INTO plan;
    RETURN (plan -> 0 -> 'Plan' ->> 'Shared Hit Blocks')::int
         + (plan -> 0 -> 'Plan' ->> 'Shared Read Blocks')::int;
END;
$$;

SELECT c.relname AS index, pg_size_pretty(pg_relation_size(c.oid)) AS size
FROM pg_class c
WHERE c.relname LIKE 'bpt\_%' AND c.relkind = 'i'
ORDER BY c.relname;
