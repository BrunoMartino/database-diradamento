-- Apoio dos exemplos desta pasta (não roda sozinho; cada exemplo inclui com \ir).
--
--   wi_plan(query)      devolve o plano da consulta em texto (EXPLAIN sem custos)
--   wi_cost(query)      devolve o custo total que o planner estimou para a consulta
--   wi_estimate(query)  devolve quantas linhas o planner estima que a consulta devolve
--   wi_pages(query)     executa a consulta e devolve quantas páginas de 8 kB ela leu (Buffers)
--   wi_ms(query)        executa a consulta 3 vezes e devolve a mediana do tempo, em ms
--   wi_check(ok, msg)   conferência: mostra "✔ msg" ou aborta o arquivo com erro
--   wi_orders_rows(a,b) gera as linhas de wi_orders com id de a até b (exemplos 05 e 06)
--   wi_orders_build(n)  recria wi_orders com n linhas e sem índice secundário

\pset tuples_only on
\pset pager off
SET client_min_messages = warning;

CREATE OR REPLACE FUNCTION wi_plan(query text) RETURNS text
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

CREATE OR REPLACE FUNCTION wi_cost(query text) RETURNS numeric
LANGUAGE plpgsql AS $$
DECLARE
    plan json;
BEGIN
    EXECUTE 'EXPLAIN (FORMAT JSON) ' || query INTO plan;
    RETURN (plan -> 0 -> 'Plan' ->> 'Total Cost')::numeric;
END $$;

CREATE OR REPLACE FUNCTION wi_estimate(query text) RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
    plan json;
BEGIN
    EXECUTE 'EXPLAIN (FORMAT JSON) ' || query INTO plan;
    RETURN (plan -> 0 -> 'Plan' ->> 'Plan Rows')::bigint;
END $$;

CREATE OR REPLACE FUNCTION wi_pages(query text) RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
    plan json;
BEGIN
    EXECUTE 'EXPLAIN (ANALYZE, BUFFERS, TIMING OFF, FORMAT JSON) ' || query INTO plan;
    RETURN (plan -> 0 -> 'Plan' ->> 'Shared Hit Blocks')::bigint
         + (plan -> 0 -> 'Plan' ->> 'Shared Read Blocks')::bigint;
END $$;

CREATE OR REPLACE FUNCTION wi_ms(query text) RETURNS numeric
LANGUAGE plpgsql AS $$
DECLARE
    plan  json;
    times numeric[] := '{}';
BEGIN
    FOR i IN 1..3 LOOP
        EXECUTE 'EXPLAIN (ANALYZE, TIMING OFF, FORMAT JSON) ' || query INTO plan;
        times := times || (plan -> 0 ->> 'Execution Time')::numeric;
    END LOOP;
    RETURN round((SELECT t FROM unnest(times) t ORDER BY t OFFSET 1 LIMIT 1), 2);
END $$;

CREATE OR REPLACE FUNCTION wi_check(ok boolean, msg text) RETURNS text
LANGUAGE plpgsql AS $$
BEGIN
    IF ok IS NOT TRUE THEN
        RAISE EXCEPTION 'não confere: %', msg;
    END IF;
    RETURN '   ✔ ' || msg;
END $$;

-- Linhas de wi_orders: sete colunas filtráveis, com valores espalhados por
-- fórmula (multiplicar o id por um primo e tirar o resto), para que os
-- inserts caiam em pontos diferentes de cada índice, como numa carga real.
-- Os divisores não têm fator comum entre si, para uma coluna não determinar a outra.
CREATE OR REPLACE FUNCTION wi_orders_rows(first_id int, last_id int)
RETURNS TABLE (id int, customer_id int, seller_id int, product_id int, region int,
               channel int, status text, created_on date, total numeric)
LANGUAGE sql AS $$
    SELECT g,
           (g::bigint * 7919 % 20000)::int,
           (g::bigint * 104729 % 1999)::int,
           (g::bigint * 1299709 % 4999)::int,
           (g::bigint * 31 % 27)::int,
           (g::bigint * 17 % 7)::int,
           (ARRAY['new', 'paid', 'paid', 'paid', 'packed', 'shipped', 'shipped',
                  'delivered', 'delivered', 'delivered', 'canceled'])[g % 11 + 1],
           date '2026-01-01' + (g::bigint * 37 % 361)::int,
           (g::bigint * 7907 % 99991) / 100.0
    FROM generate_series(first_id, last_id) g
$$;

CREATE OR REPLACE FUNCTION wi_orders_build(n_rows int) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    DROP TABLE IF EXISTS wi_orders;
    CREATE TABLE wi_orders (
        id          int PRIMARY KEY,
        customer_id int NOT NULL,
        seller_id   int NOT NULL,
        product_id  int NOT NULL,
        region      int NOT NULL,
        channel     int NOT NULL,
        status      text NOT NULL,
        created_on  date NOT NULL,
        total       numeric(10, 2) NOT NULL
    );
    INSERT INTO wi_orders SELECT * FROM wi_orders_rows(1, n_rows);
END $$;
