-- Indexação no PostgreSQL · PostgreSQL · 04: a escrita avisa todos os índices
--
-- Uma tabela com 5 índices. Para cada comando de UMA linha, o WAL mostra em
-- quais relações o PostgreSQL escreveu:
--   UPDATE em coluna sem índice, com espaço na página (HOT)  só o heap
--   UPDATE em coluna indexada (inclusive a PK)               heap + os 5 índices
--   INSERT                                                   heap + os 5 índices
--   DELETE                                                   só o heap
-- No UPDATE de uma coluna indexada, os outros 4 índices recebem entrada nova
-- sem que a coluna deles tenha mudado: a linha mudou de endereço (exemplo 01).
--
-- pg_walinspect lê o WAL já gravado em disco; o COMMIT de cada comando é
-- quem grava. Por isso a medição é sempre "marca, comando, leitura".
-- Tabela própria de 100 mil linhas, recriada a cada execução. Uma sessão só.
--
-- Rodar: tools/run src/indexing/postgres_indexing/postgresql/04_write_touches_every_index.sql

-- @setup
CREATE EXTENSION IF NOT EXISTS pg_walinspect;
DROP TABLE IF EXISTS pgidx_orders;
-- fillfactor 90 deixa espaço livre em cada página (o HOT precisa dele);
-- autovacuum desligado para nenhum outro processo escrever nesta tabela
-- durante a medição.
CREATE TABLE pgidx_orders (
    id          bigint      PRIMARY KEY,
    customer_id int         NOT NULL,
    status      text        NOT NULL,
    total_cents int         NOT NULL,
    created_at  timestamptz NOT NULL,
    notes       text        NOT NULL
) WITH (fillfactor = 90, autovacuum_enabled = false);
INSERT INTO pgidx_orders
SELECT n, n % 5000, 'pending', (n * 37) % 100000,
       timestamptz '2024-01-01 00:00:00+00' + n * interval '1 minute', 'note ' || n
FROM generate_series(1, 100000) AS n;
CREATE INDEX pgidx_orders_customer ON pgidx_orders (customer_id);
CREATE INDEX pgidx_orders_status   ON pgidx_orders (status);
CREATE INDEX pgidx_orders_total    ON pgidx_orders (total_cents);
CREATE INDEX pgidx_orders_created  ON pgidx_orders (created_at);
VACUUM (ANALYZE) pgidx_orders;
-- Guarda a posição atual do WAL numa variável da sessão.
CREATE OR REPLACE FUNCTION pgidx_wal_mark() RETURNS pg_lsn AS $$
    SELECT set_config('pgidx.wal_mark', pg_current_wal_insert_lsn()::text, false)::pg_lsn;
$$ LANGUAGE sql;
-- Registros de WAL gravados desde a marca, por relação: a tabela primeiro,
-- depois os índices.
CREATE OR REPLACE FUNCTION pgidx_wal_since_mark()
RETURNS TABLE (relation name, record text, records bigint) AS $$
    SELECT c.relname, b.resource_manager || '/' || b.record_type, count(DISTINCT b.start_lsn)
    FROM pg_get_wal_block_info(current_setting('pgidx.wal_mark')::pg_lsn, pg_current_wal_insert_lsn()) AS b
    JOIN pg_class AS c ON c.relfilenode = b.relfilenode
    WHERE c.relname LIKE 'pgidx_orders%'
    GROUP BY c.relname, c.relkind, b.resource_manager, b.record_type
    ORDER BY (c.relkind = 'i'), c.relname, 2;
$$ LANGUAGE sql;

-- @A [valor 5]  cinco índices: o da PK e mais quatro
SELECT count(*) AS indexes FROM pg_indexes WHERE tablename = 'pgidx_orders';

-- UPDATE em coluna sem índice (notes), com espaço livre na página.
-- @A [linhas 1]
SELECT pgidx_wal_mark();
UPDATE pgidx_orders SET notes = 'changed' WHERE id = 1000;

-- @A [valor Heap/HOT_UPDATE]  um registro no heap e mais nada
SELECT record, relation, records FROM pgidx_wal_since_mark();

-- @A [valor 0]  nenhum índice foi tocado
SELECT count(DISTINCT relation) AS indexes_written FROM pgidx_wal_since_mark() WHERE record LIKE 'Btree/%';

-- UPDATE em coluna indexada (status).
-- @A [linhas 1]
SELECT pgidx_wal_mark();
UPDATE pgidx_orders SET status = 'paid' WHERE id = 2000;

-- @A [linhas 6]  uma versão nova no heap e uma entrada nova em cada índice
SELECT record, relation, records FROM pgidx_wal_since_mark();

-- @A [valor 5]  os 5 índices foram escritos, não só o de status
SELECT count(DISTINCT relation) AS indexes_written FROM pgidx_wal_since_mark() WHERE record LIKE 'Btree/%';

-- UPDATE da PK: para o PostgreSQL é uma coluna indexada como outra qualquer.
-- @A [linhas 1]
SELECT pgidx_wal_mark();
UPDATE pgidx_orders SET id = 900000 WHERE id = 4000;

-- @A [valor 5]
SELECT count(DISTINCT relation) AS indexes_written FROM pgidx_wal_since_mark() WHERE record LIKE 'Btree/%';

-- INSERT: uma entrada em cada índice.
-- @A [linhas 1]
SELECT pgidx_wal_mark();
INSERT INTO pgidx_orders VALUES (100001, 7, 'pending', 1990, '2025-01-01 00:00:00+00', 'new');

-- @A [valor 5]
SELECT count(DISTINCT relation) AS indexes_written FROM pgidx_wal_since_mark() WHERE record LIKE 'Btree/%';

-- DELETE: só marca a linha no heap. As entradas dos 5 índices ficam para o VACUUM.
-- @A [linhas 1]
SELECT pgidx_wal_mark();
DELETE FROM pgidx_orders WHERE id = 3000;

-- @A [valor Heap/DELETE]
SELECT record, relation, records FROM pgidx_wal_since_mark();

-- @A [valor 0]
SELECT count(DISTINCT relation) AS indexes_written FROM pgidx_wal_since_mark() WHERE record LIKE 'Btree/%';

-- Os contadores da tabela contam a mesma história: 3 UPDATEs, 1 deles HOT.
-- @A [valor 1]
SELECT pg_stat_force_next_flush();
SELECT n_tup_hot_upd, n_tup_upd, n_tup_del FROM pg_stat_user_tables WHERE relname = 'pgidx_orders';
