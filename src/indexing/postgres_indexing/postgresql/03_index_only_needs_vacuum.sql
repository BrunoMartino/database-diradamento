-- Indexação no PostgreSQL · PostgreSQL · 03: o index-only scan depende do VACUUM
--
-- O índice não sabe quais versões de linha são visíveis: quem sabe é o heap.
-- O index-only scan só dispensa o heap nas páginas marcadas como all-visible
-- no visibility map, e quem marca é o VACUUM. Depois de um UPDATE o nó
-- continua se chamando "Index Only Scan", mas vai ao heap (Heap Fetches > 0).
--
-- E nem todo VACUUM resolve: quando menos de 2% das páginas têm itens mortos,
-- o VACUUM pula a limpeza dos índices, e as páginas com itens mortos ficam
-- fora do visibility map. VACUUM (INDEX_CLEANUP ON) força a limpeza.
--
-- Tabela própria de 100 mil linhas, recriada a cada execução. Uma sessão só.
--
-- Rodar: tools/run src/indexing/postgres_indexing/postgresql/03_index_only_needs_vacuum.sql

-- @setup
CREATE EXTENSION IF NOT EXISTS pg_visibility;
DROP TABLE IF EXISTS pgidx_events;
CREATE TABLE pgidx_events (
    id      bigint PRIMARY KEY,
    kind    text   NOT NULL,
    payload text   NOT NULL
);
INSERT INTO pgidx_events
SELECT n, 'click', repeat('x', 40) FROM generate_series(1, 100000) AS n;
VACUUM (ANALYZE) pgidx_events;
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
-- Páginas do heap que o visibility map NÃO marca como all-visible.
CREATE OR REPLACE FUNCTION pgidx_pages_not_all_visible() RETURNS bigint AS $$
    SELECT pg_relation_size('pgidx_events') / 8192 - all_visible
    FROM pg_visibility_map_summary('pgidx_events');
$$ LANGUAGE sql;

-- @A [valor 0]  depois do VACUUM do setup, todas as páginas estão no visibility map
SELECT pgidx_pages_not_all_visible() AS pages_not_all_visible, pg_relation_size('pgidx_events') / 8192 AS heap_pages;

-- @A [valor Index Only Scan using pgidx_events_pkey on pgidx_events (actual rows=1000 loops=1)]
PREPARE first_thousand AS SELECT id FROM pgidx_events WHERE id <= 1000;
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF) EXECUTE first_thousand;

-- @A [valor 0]  nenhuma ida ao heap
SELECT heap_fetches, pages, node FROM pgidx_explain('first_thousand');

-- Um UPDATE em 500 dessas linhas (que nem muda valor) cria versões novas e
-- tira as páginas delas do visibility map.
-- @A [linhas 500]
UPDATE pgidx_events SET payload = payload WHERE id <= 1000 AND id % 2 = 0;

-- @A [valor > 0]
SELECT pgidx_pages_not_all_visible() AS pages_not_all_visible;

-- @A [valor > 0]  o nó é o mesmo, mas agora ele confere a visibilidade no heap
SELECT heap_fetches, pages, node FROM pgidx_explain('first_thousand') WHERE node = 'Index Only Scan';

-- VACUUM comum: os itens mortos estão em menos de 2% das páginas, e ele
-- avisa "index scan bypassed". Essas páginas continuam fora do visibility map.
-- @A
VACUUM (VERBOSE) pgidx_events;

-- @A [valor > 0]
SELECT pgidx_pages_not_all_visible() AS pages_not_all_visible;

-- @A [valor > 0]  as 500 linhas vivas que dividem página com itens mortos ainda custam uma ida ao heap
SELECT heap_fetches, pages, node FROM pgidx_explain('first_thousand') WHERE node = 'Index Only Scan';

-- Forçando a limpeza dos índices, os itens mortos somem e as páginas voltam.
-- @A
VACUUM (INDEX_CLEANUP ON) pgidx_events;

-- @A [valor 0]
SELECT pgidx_pages_not_all_visible() AS pages_not_all_visible;

-- @A [valor 0]  o salto para o heap sumiu de novo
SELECT heap_fetches, pages, node FROM pgidx_explain('first_thousand') WHERE node = 'Index Only Scan';
