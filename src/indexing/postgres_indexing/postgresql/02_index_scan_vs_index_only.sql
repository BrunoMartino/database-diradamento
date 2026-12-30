-- Indexação no PostgreSQL · PostgreSQL · 02: index scan × index-only scan
--
-- Index scan: acha a entrada no índice e dá UM salto até o heap para buscar a
-- linha. Index-only scan: tudo o que a consulta pede já está no índice e o
-- salto não acontece ("Heap Fetches: 0"). Para uma linha a diferença é
-- nenhuma; para milhares de linhas espalhadas pelo heap, é de 287 páginas
-- para 11.
--
-- Mede em páginas (Buffers do EXPLAIN), que não dependem da carga da máquina.
-- Só lê: pode rodar quantas vezes quiser. Pressupõe 00_setup.sql
-- (pgidx_users, 1 milhão de linhas). Uma sessão só.
--
-- Rodar: tools/run src/indexing/postgres_indexing/postgresql/02_index_scan_vs_index_only.sql

-- @setup
CREATE EXTENSION IF NOT EXISTS pageinspect;
DROP INDEX IF EXISTS pgidx_users_created_at_name;
-- Roda uma consulta preparada com EXPLAIN (ANALYZE, BUFFERS) e devolve os
-- números do nó do topo: páginas tocadas, idas ao heap e o tipo do nó.
CREATE OR REPLACE FUNCTION pgidx_explain(prepared text)
RETURNS TABLE (pages int, heap_fetches int, node text) AS $$
DECLARE
    plan jsonb;
BEGIN
    EXECUTE 'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) EXECUTE ' || quote_ident(prepared) INTO plan;
    plan := plan -> 0 -> 'Plan';
    RETURN QUERY SELECT (plan ->> 'Shared Hit Blocks')::int + (plan ->> 'Shared Read Blocks')::int,
                        (plan ->> 'Heap Fetches')::int,
                        plan ->> 'Node Type';
END;
$$ LANGUAGE plpgsql;

-- @A [valor 3]  os três índices têm 3 níveis: raiz, um nível interno e folhas
SELECT level + 1 AS levels FROM bt_metap('pgidx_users_email');

-- Uma linha, todas as colunas: o índice acha o TID e o heap entrega a linha.
-- @A [linhas 1]
PREPARE one_row AS SELECT * FROM pgidx_users WHERE email = 'user0500000@example.com';
EXECUTE one_row;

-- @A [valor Index Scan using pgidx_users_email on pgidx_users (actual rows=1 loops=1)]
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF) EXECUTE one_row;

-- @A [valor 4]  3 páginas do índice + 1 do heap: o salto
SELECT pages, node FROM pgidx_explain('one_row');

-- A mesma linha, pedindo só a coluna indexada: o heap fica de fora.
-- @A [linhas 1]
PREPARE one_row_index_only AS SELECT email FROM pgidx_users WHERE email = 'user0500000@example.com';
EXECUTE one_row_index_only;

-- @A [valor Index Only Scan using pgidx_users_email on pgidx_users (actual rows=1 loops=1)]
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF) EXECUTE one_row_index_only;

-- @A [valor 4]  nenhuma ida ao heap; para UMA linha a conta de páginas não muda: 3 do índice + 1 do visibility map
SELECT pages, heap_fetches, node FROM pgidx_explain('one_row_index_only') WHERE heap_fetches = 0;

-- Pedindo a PK pelo índice de email: o índice de email não tem o id (guarda
-- TID, não PK), então o heap volta. No InnoDB esta consulta é coberta.
-- @A [valor Index Scan using pgidx_users_email on pgidx_users (actual rows=1 loops=1)]
PREPARE pk_by_email AS SELECT id FROM pgidx_users WHERE email = 'user0500000@example.com';
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF) EXECUTE pk_by_email;

-- Pela PK é igual a qualquer outro índice: 3 páginas do índice + 1 do heap.
-- @A [linhas 1]
PREPARE one_row_by_pk AS SELECT * FROM pgidx_users WHERE id = 500000;
EXECUTE one_row_by_pk;

-- @A [valor Index Scan using pgidx_users_pkey on pgidx_users (actual rows=1 loops=1)]
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF) EXECUTE one_row_by_pk;

-- @A [valor 4]
SELECT pages, node FROM pgidx_explain('one_row_by_pk');

-- Um dia inteiro (2.738 linhas espalhadas pelo heap), todas as colunas.
-- @A [valor 2738]
PREPARE one_day AS
    SELECT * FROM pgidx_users WHERE created_at >= '2024-03-01' AND created_at < '2024-03-02';
SELECT count(*) FROM pgidx_users WHERE created_at >= '2024-03-01' AND created_at < '2024-03-02';

-- @A
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF) EXECUTE one_day;

-- @A [valor > 250]  o salto se repete: quase todas as páginas lidas são do heap
SELECT pages, node FROM pgidx_explain('one_day');

-- O mesmo dia, pedindo só a coluna indexada.
-- @A [valor Index Only Scan using pgidx_users_created_at on pgidx_users (actual rows=2738 loops=1)]
PREPARE one_day_index_only AS
    SELECT created_at FROM pgidx_users WHERE created_at >= '2024-03-01' AND created_at < '2024-03-02';
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF) EXECUTE one_day_index_only;

-- @A [valor < 20]  só as páginas do índice (mais uma do visibility map)
SELECT pages, heap_fetches, node FROM pgidx_explain('one_day_index_only') WHERE heap_fetches = 0;

-- Uma coluna a mais (name) e o heap volta. Um índice que cobre a consulta
-- (INCLUDE) resolve dentro do índice de novo.
-- @A [valor > 250]
PREPARE one_day_with_name AS
    SELECT created_at, name FROM pgidx_users WHERE created_at >= '2024-03-01' AND created_at < '2024-03-02';
SELECT pages, node FROM pgidx_explain('one_day_with_name');

-- @A
CREATE INDEX pgidx_users_created_at_name ON pgidx_users (created_at) INCLUDE (name);

-- @A [valor Index Only Scan using pgidx_users_created_at_name on pgidx_users (actual rows=2738 loops=1)]
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF) EXECUTE one_day_with_name;

-- @A [valor < 30]
SELECT pages, heap_fetches, node FROM pgidx_explain('one_day_with_name') WHERE heap_fetches = 0;

-- @A
DROP INDEX pgidx_users_created_at_name;
