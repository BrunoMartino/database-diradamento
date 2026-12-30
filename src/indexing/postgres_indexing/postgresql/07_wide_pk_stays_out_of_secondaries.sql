-- Indexação no PostgreSQL · PostgreSQL · 07: PK larga não incha os outros índices
--
-- Como o índice secundário guarda o TID e não a PK, o tamanho da PK só pesa
-- no índice da própria PK. Duas tabelas com as mesmas 200 mil linhas e o mesmo
-- índice em user_id; só muda a PK:
--   pgidx_events_bigint   id bigint  (8 bytes)
--   pgidx_events_uuid     id text    (UUID em texto, 36 caracteres)
-- No InnoDB a mesma troca deixa cada índice secundário mais de 2 vezes maior
-- (../../mysql_indexing/mysql/03_wide_pk_bloats_secondaries.sql).
--
-- Tabelas próprias, recriadas a cada execução. Uma sessão só.
--
-- Rodar: tools/run src/indexing/postgres_indexing/postgresql/07_wide_pk_stays_out_of_secondaries.sql

-- @setup
DROP TABLE IF EXISTS pgidx_events_bigint, pgidx_events_uuid;
CREATE TABLE pgidx_events_bigint (
    id      bigint PRIMARY KEY,
    user_id int    NOT NULL,
    kind    text   NOT NULL
);
CREATE TABLE pgidx_events_uuid (
    id      text PRIMARY KEY,
    user_id int  NOT NULL,
    kind    text NOT NULL
);
INSERT INTO pgidx_events_bigint
SELECT n, n % 20000, 'click' FROM generate_series(1, 200000) AS n;
-- O UUID em texto sai do MD5 do id, para a carga ser sempre igual. O ORDER BY
-- insere na ordem da PK: assim a diferença de tamanho do índice da PK vem só
-- da largura da chave, não de páginas divididas por inserção fora de ordem.
INSERT INTO pgidx_events_uuid
SELECT md5(id::text)::uuid::text AS uuid, user_id, kind FROM pgidx_events_bigint ORDER BY uuid;
CREATE INDEX pgidx_events_bigint_user ON pgidx_events_bigint (user_id);
CREATE INDEX pgidx_events_uuid_user   ON pgidx_events_uuid (user_id);
VACUUM (ANALYZE) pgidx_events_bigint;
VACUUM (ANALYZE) pgidx_events_uuid;

-- @A [valor 36]  a PK em texto tem 36 bytes; a bigint, 8
SELECT octet_length(id) AS uuid_pk_bytes, id FROM pgidx_events_uuid LIMIT 1;

-- @A [linhas 4]  tamanho de cada índice, em páginas de 8 KB
SELECT c.relname AS index_name, pg_relation_size(c.oid) / 8192 AS pages
FROM pg_class AS c
WHERE c.relname IN ('pgidx_events_bigint_pkey', 'pgidx_events_uuid_pkey',
                    'pgidx_events_bigint_user', 'pgidx_events_uuid_user')
ORDER BY c.relname;

-- @A [valor > 2]  o índice da PK cresce com a largura da chave...
SELECT round(pg_relation_size('pgidx_events_uuid_pkey')::numeric
           / pg_relation_size('pgidx_events_bigint_pkey'), 2) AS pk_index_times_bigger;

-- @A [valor 1.00]  ...e o índice em user_id tem o mesmo tamanho nas duas tabelas
SELECT round(pg_relation_size('pgidx_events_uuid_user')::numeric
           / pg_relation_size('pgidx_events_bigint_user'), 2) AS secondary_index_times_bigger;
