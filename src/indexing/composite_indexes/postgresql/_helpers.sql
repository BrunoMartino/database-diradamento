-- Apoio dos exemplos desta pasta (não roda sozinho; cada exemplo inclui com \ir).
--
--   ci_plan(query)       devolve o plano da consulta em texto (EXPLAIN sem custos)
--   ci_heap_fetches(query)  executa a consulta e devolve o "Heap Fetches" do Index Only Scan (NULL se não houver)
--   ci_pages(query)      executa a consulta e devolve quantas páginas de 8 kB ela leu (Buffers)
--   ci_check(ok, msg)    conferência: mostra "✔ msg" ou aborta o arquivo com erro
--   ci_drop_indexes(t)   remove todos os índices secundários da tabela t (a chave primária fica)

\pset tuples_only on
\pset pager off
SET client_min_messages = warning;

CREATE OR REPLACE FUNCTION ci_plan(query text) RETURNS text
LANGUAGE plpgsql AS $$
DECLARE
    line text;
    plan text := '';
BEGIN
    FOR line IN EXECUTE 'EXPLAIN (COSTS OFF) ' || query LOOP
        plan := plan || line || E'\n';
    END LOOP;
    RETURN plan;
END $$;

CREATE OR REPLACE FUNCTION ci_heap_fetches(query text) RETURNS int
LANGUAGE plpgsql AS $$
DECLARE
    line text;
BEGIN
    FOR line IN EXECUTE 'EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF) ' || query LOOP
        IF line ~ 'Heap Fetches: ' THEN
            RETURN (regexp_match(line, 'Heap Fetches: (\d+)'))[1]::int;
        END IF;
    END LOOP;
    RETURN NULL;
END $$;

CREATE OR REPLACE FUNCTION ci_pages(query text) RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
    plan json;
BEGIN
    EXECUTE 'EXPLAIN (ANALYZE, BUFFERS, TIMING OFF, FORMAT JSON) ' || query INTO plan;
    RETURN (plan -> 0 -> 'Plan' ->> 'Shared Hit Blocks')::bigint
         + (plan -> 0 -> 'Plan' ->> 'Shared Read Blocks')::bigint;
END $$;

CREATE OR REPLACE FUNCTION ci_check(ok boolean, msg text) RETURNS text
LANGUAGE plpgsql AS $$
BEGIN
    IF ok IS NOT TRUE THEN
        RAISE EXCEPTION 'não confere: %', msg;
    END IF;
    RETURN '   ✔ ' || msg;
END $$;

CREATE OR REPLACE FUNCTION ci_drop_indexes(table_name regclass) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
    index_name regclass;
BEGIN
    FOR index_name IN SELECT indexrelid::regclass FROM pg_index
                      WHERE indrelid = table_name AND NOT indisprimary LOOP
        EXECUTE 'DROP INDEX ' || index_name;
    END LOOP;
END $$;
