-- Indexação no PostgreSQL · PostgreSQL · 05: quanto custa atualizar 50 mil linhas
--
-- O mesmo UPDATE de 50.000 linhas (25% da tabela) em quatro situações.
-- n_tup_upd e n_tup_hot_upd dizem quantos foram HOT; o WAL e o tamanho dos
-- índices dizem quanto cada índice trabalhou.
--
--   A  5 índices, páginas com folga, coluna sem índice   todos HOT, índices intactos
--   B  5 índices, páginas com folga, coluna indexada     nenhum HOT, os 5 índices recebem 50.000 entradas
--   C  5 índices, páginas cheias,    coluna sem índice   nenhum HOT: não basta a coluna não ter índice
--   D  1 índice,  páginas cheias,    coluna sem índice   nenhum HOT, mas só 1 índice para avisar
--
-- "Páginas com folga" é fillfactor 70; "cheias" é o padrão, 100.
-- Três tabelas de 200 mil linhas, recriadas a cada execução. Uma sessão só.
--
-- Rodar: tools/run src/indexing/postgres_indexing/postgresql/05_hot_update_needs_room.sql

-- @setup
CREATE EXTENSION IF NOT EXISTS pg_walinspect;
DROP TABLE IF EXISTS pgidx_roomy, pgidx_packed, pgidx_packed_one_index;
-- a, b, c, d: colunas indexadas. free: coluna sem índice.
-- autovacuum desligado para nenhum outro processo escrever durante a medição.
CREATE TABLE pgidx_roomy (
    id bigint PRIMARY KEY, a int NOT NULL, b int NOT NULL, c int NOT NULL, d int NOT NULL,
    free int NOT NULL, pad text NOT NULL
) WITH (fillfactor = 70, autovacuum_enabled = false);
CREATE TABLE pgidx_packed (LIKE pgidx_roomy INCLUDING ALL) WITH (fillfactor = 100, autovacuum_enabled = false);
CREATE TABLE pgidx_packed_one_index (LIKE pgidx_roomy INCLUDING ALL) WITH (fillfactor = 100, autovacuum_enabled = false);
INSERT INTO pgidx_roomy SELECT n, n, n, n, n, 0, repeat('x', 60) FROM generate_series(1, 200000) AS n;
INSERT INTO pgidx_packed SELECT * FROM pgidx_roomy;
INSERT INTO pgidx_packed_one_index SELECT * FROM pgidx_roomy;
CREATE INDEX pgidx_roomy_a ON pgidx_roomy (a);
CREATE INDEX pgidx_roomy_b ON pgidx_roomy (b);
CREATE INDEX pgidx_roomy_c ON pgidx_roomy (c);
CREATE INDEX pgidx_roomy_d ON pgidx_roomy (d);
CREATE INDEX pgidx_packed_a ON pgidx_packed (a);
CREATE INDEX pgidx_packed_b ON pgidx_packed (b);
CREATE INDEX pgidx_packed_c ON pgidx_packed (c);
CREATE INDEX pgidx_packed_d ON pgidx_packed (d);
VACUUM (ANALYZE) pgidx_roomy;
VACUUM (ANALYZE) pgidx_packed;
VACUUM (ANALYZE) pgidx_packed_one_index;
-- Guarda a posição atual do WAL numa variável da sessão.
CREATE OR REPLACE FUNCTION pgidx_wal_mark() RETURNS pg_lsn AS $$
    SELECT set_config('pgidx.wal_mark', pg_current_wal_insert_lsn()::text, false)::pg_lsn;
$$ LANGUAGE sql;
-- Para cada índice da tabela: registros de WAL gravados nele desde a marca
-- e o tamanho atual em páginas.
CREATE OR REPLACE FUNCTION pgidx_index_writes(tbl regclass)
RETURNS TABLE (index_name name, wal_records bigint, pages bigint) AS $$
    SELECT c.relname, count(DISTINCT b.start_lsn), pg_relation_size(c.oid) / 8192
    FROM pg_index AS i
    JOIN pg_class AS c ON c.oid = i.indexrelid
    LEFT JOIN pg_get_wal_block_info(current_setting('pgidx.wal_mark')::pg_lsn, pg_current_wal_insert_lsn()) AS b
           ON b.relfilenode = c.relfilenode AND b.resource_manager = 'Btree'
    WHERE i.indrelid = tbl
    GROUP BY c.relname, c.oid
    ORDER BY c.relname;
$$ LANGUAGE sql;
-- Bytes de registros de WAL desde a marca, sem contar as imagens de página
-- inteira que o PostgreSQL grava depois de um checkpoint.
CREATE OR REPLACE FUNCTION pgidx_wal_size() RETURNS text AS $$
    SELECT pg_size_pretty(sum(record_size))
    FROM pg_get_wal_stats(current_setting('pgidx.wal_mark')::pg_lsn, pg_current_wal_insert_lsn());
$$ LANGUAGE sql;

-- @A [valor 551]  ponto de partida: cada índice das três tabelas tem 551 páginas
SELECT DISTINCT pg_relation_size(indexrelid) / 8192 AS pages_per_index
FROM pg_index
WHERE indrelid IN ('pgidx_roomy'::regclass, 'pgidx_packed'::regclass, 'pgidx_packed_one_index'::regclass);

-- A: 5 índices, páginas com folga, coluna sem índice.
-- @A
SELECT pgidx_wal_mark();
UPDATE pgidx_roomy SET free = free + 1 WHERE id % 4 = 0;
SELECT pg_stat_force_next_flush();

-- @A [valor 50000]  os 50.000 UPDATEs foram HOT
SELECT n_tup_hot_upd, n_tup_upd FROM pg_stat_user_tables WHERE relname = 'pgidx_roomy';

-- @A [valor 0]  nenhum registro de WAL em índice nenhum, e nenhum cresceu (5 x 551 páginas)
SELECT sum(wal_records) AS index_wal_records, sum(pages) AS index_pages, pgidx_wal_size() AS wal
FROM pgidx_index_writes('pgidx_roomy');

-- B: a mesma tabela, agora mudando uma coluna indexada (a).
-- @A
SELECT pgidx_wal_mark();
UPDATE pgidx_roomy SET a = a + 1000000 WHERE id % 4 = 1;
SELECT pg_stat_force_next_flush();

-- @A [valor 50000]  n_tup_hot_upd não saiu de 50.000: nenhum dos novos foi HOT
SELECT n_tup_hot_upd, n_tup_upd FROM pg_stat_user_tables WHERE relname = 'pgidx_roomy';

-- @A [linhas 5]  os 5 índices receberam entradas e cresceram, não só o da coluna a
SELECT * FROM pgidx_index_writes('pgidx_roomy');

-- @A [valor >= 50000]  pelo menos um registro de WAL por linha, em cada índice
SELECT min(wal_records) AS fewest_records_in_one_index, sum(wal_records) AS index_wal_records,
       sum(pages) AS index_pages, pgidx_wal_size() AS wal
FROM pgidx_index_writes('pgidx_roomy');

-- C: 5 índices, páginas cheias, coluna sem índice.
-- @A
SELECT pgidx_wal_mark();
UPDATE pgidx_packed SET free = free + 1 WHERE id % 4 = 0;
SELECT pg_stat_force_next_flush();

-- @A [valor 0]  nenhum HOT: a versão nova não coube na página da antiga
SELECT n_tup_hot_upd, n_tup_upd, n_tup_newpage_upd FROM pg_stat_user_tables WHERE relname = 'pgidx_packed';

-- @A [linhas 5]  mesmo resultado de mudar uma coluna indexada
SELECT * FROM pgidx_index_writes('pgidx_packed');

-- @A [valor >= 50000]
SELECT min(wal_records) AS fewest_records_in_one_index, sum(wal_records) AS index_wal_records,
       sum(pages) AS index_pages, pgidx_wal_size() AS wal
FROM pgidx_index_writes('pgidx_packed');

-- D: o mesmo UPDATE do caso C numa tabela que só tem o índice da PK.
-- @A
SELECT pgidx_wal_mark();
UPDATE pgidx_packed_one_index SET free = free + 1 WHERE id % 4 = 0;
SELECT pg_stat_force_next_flush();

-- @A [valor 0]
SELECT n_tup_hot_upd, n_tup_upd, n_tup_newpage_upd FROM pg_stat_user_tables WHERE relname = 'pgidx_packed_one_index';

-- @A [linhas 1]  só existe um índice para avisar
SELECT * FROM pgidx_index_writes('pgidx_packed_one_index');

-- @A [valor < 60000]  um quinto do trabalho do caso C nos índices
SELECT sum(wal_records) AS index_wal_records, sum(pages) AS index_pages, pgidx_wal_size() AS wal
FROM pgidx_index_writes('pgidx_packed_one_index');
