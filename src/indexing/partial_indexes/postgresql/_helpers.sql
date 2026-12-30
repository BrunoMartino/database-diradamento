-- Índices parciais · PostgreSQL · apoio (não roda sozinho)
--
-- Incluído no topo dos exemplos da pasta com \ir _helpers.sql. Deixa a
-- saída do psql enxuta e cria as funções de conferência e de medição.
-- pageinspect é uma extensão que acompanha o PostgreSQL (contrib); aqui ela
-- serve para contar as entradas que existem fisicamente dentro de um índice.

\pset tuples_only on
SET client_min_messages = warning;
CREATE EXTENSION IF NOT EXISTS pageinspect;

-- Plano que o planner escolhe para a consulta, em texto (EXPLAIN sem custos).
CREATE OR REPLACE FUNCTION pi_plan(query text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE
    line text;
    plan text := '';
BEGIN
    FOR line IN EXECUTE 'EXPLAIN (COSTS OFF) ' || query LOOP
        plan := plan || line || E'\n';
    END LOOP;
    RETURN plan;
END $$;

-- Conferência: erro quando a condição não vale, linha "✔" quando vale.
CREATE OR REPLACE FUNCTION pi_check(ok boolean, msg text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN
    IF ok IS NOT TRUE THEN
        RAISE EXCEPTION 'não confere: %', msg;
    END IF;
    RETURN '    ✔ ' || msg;
END $$;

-- Páginas de 8 kB (tabela + índice) que a consulta toca ao executar.
CREATE OR REPLACE FUNCTION pi_pages(query text) RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE
    plan json;
BEGIN
    EXECUTE 'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) ' || query INTO plan;
    RETURN (plan->0->'Plan'->>'Shared Hit Blocks')::bigint
         + (plan->0->'Plan'->>'Shared Read Blocks')::bigint;
END $$;

-- Entradas (ponteiros para linhas) que existem fisicamente num índice
-- B-tree, incluídas as que apontam para versões mortas ainda não limpas.
CREATE OR REPLACE FUNCTION pi_index_entries(idx regclass) RETURNS bigint LANGUAGE sql AS $$
    SELECT coalesce(sum(coalesce(cardinality(item.tids), 1)), 0)::bigint
    FROM generate_series(1, pg_relation_size(idx) / current_setting('block_size')::int - 1) AS page,
         LATERAL bt_page_stats(idx::text, page::int) AS stats,
         LATERAL bt_page_items(idx::text, page::int) AS item
    WHERE stats.type = 'l'                                          -- só páginas-folha
      AND NOT (stats.btpo_next <> 0 AND item.itemoffset = 1)        -- menos a "high key" da folha
$$;

-- Executa um comando de escrita e devolve o WAL que ele gerou (registros e
-- bytes). É o que EXPLAIN (ANALYZE, WAL) mostra, e vale só para o comando:
-- não se mistura com o que outras sessões escrevem ao mesmo tempo.
CREATE OR REPLACE FUNCTION pi_wal(stmt text, OUT wal_records bigint, OUT wal_bytes bigint)
LANGUAGE plpgsql AS $$
DECLARE
    plan json;
BEGIN
    EXECUTE 'EXPLAIN (ANALYZE, WAL, FORMAT JSON) ' || stmt INTO plan;
    wal_records := (plan->0->'Plan'->>'WAL Records')::bigint;
    wal_bytes   := (plan->0->'Plan'->>'WAL Bytes')::bigint;
END $$;
