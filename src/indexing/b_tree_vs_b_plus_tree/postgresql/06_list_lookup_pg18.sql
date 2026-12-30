-- B-tree vs. B+ tree · PostgreSQL 18 · 06: lista de chaves no PostgreSQL 18
-- servico: postgres18
--
-- No PostgreSQL 16, uma lista (= ANY) desce a árvore uma vez por elemento,
-- mesmo quando as chaves são vizinhas (exemplo 04). No PostgreSQL 18 o
-- EXPLAIN mostra o número de descidas ("Index Searches"), e a mesma lista de
-- vizinhas custa uma descida só, como a faixa. Com chaves espalhadas, ele
-- desce uma vez por folha visitada, não uma vez por chave.
-- Roda sozinho, com a própria tabela, no serviço postgres18:
--   docker compose up -d --wait postgres18
--
-- Rodar: tools/run src/indexing/b_tree_vs_b_plus_tree/postgresql/06_list_lookup_pg18.sql

-- @setup
DROP TABLE IF EXISTS bpt_pg18;
CREATE TABLE bpt_pg18 (id bigint NOT NULL);
INSERT INTO bpt_pg18 SELECT g FROM generate_series(1, 1000000) g;
CREATE INDEX bpt_pg18_id ON bpt_pg18 (id);
VACUUM (ANALYZE) bpt_pg18;
-- Um número do nó principal do plano em JSON: 'Index Searches', 'Shared Hit Blocks', 'Shared Read Blocks'.
CREATE OR REPLACE FUNCTION bpt_pg18_plan(query text) RETURNS json LANGUAGE plpgsql AS $$
DECLARE
    plan json;
BEGIN
    EXECUTE 'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) ' || query INTO plan;
    RETURN plan -> 0 -> 'Plan';
END;
$$;

-- @A [valor 18]  a versão do servidor
SELECT current_setting('server_version_num')::int / 10000 AS major_version, current_setting('server_version') AS version;

-- @A  aquecimento: a primeira busca de uma conexão também lê a metapágina do índice
SELECT id FROM bpt_pg18 WHERE id = 1;

-- @A  faixa de 5.000 chaves vizinhas: o plano agora traz "Index Searches"
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT id FROM bpt_pg18 WHERE id BETWEEN 500001 AND 505000;

-- @A [valor 1]  a faixa: 1 descida
SELECT (p ->> 'Index Searches')::int AS index_searches,
       (p ->> 'Shared Hit Blocks')::int + (p ->> 'Shared Read Blocks')::int AS pages_touched
FROM bpt_pg18_plan('SELECT id FROM bpt_pg18 WHERE id BETWEEN 500001 AND 505000') p;

-- @A  as mesmas 5.000 chaves pedidas em lista
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT id FROM bpt_pg18 WHERE id = ANY (ARRAY(SELECT generate_series(500001, 505000))::bigint[]);

-- @A [valor 1]  lista de vizinhas: 1 descida e as mesmas páginas da faixa (no PostgreSQL 16 foram 15.001 páginas)
SELECT (p ->> 'Index Searches')::int AS index_searches,
       (p ->> 'Shared Hit Blocks')::int + (p ->> 'Shared Read Blocks')::int AS pages_touched
FROM bpt_pg18_plan('SELECT id FROM bpt_pg18 WHERE id = ANY (ARRAY(SELECT generate_series(500001, 505000))::bigint[])') p;

-- @A [valor < 30]
SELECT (p ->> 'Shared Hit Blocks')::int + (p ->> 'Shared Read Blocks')::int AS pages_touched
FROM bpt_pg18_plan('SELECT id FROM bpt_pg18 WHERE id = ANY (ARRAY(SELECT generate_series(500001, 505000))::bigint[])') p;

-- @A [valor 2733]  5.000 chaves espalhadas (uma a cada 200): uma descida por folha visitada (o índice tem 2.733 folhas), não 5.000
SELECT (p ->> 'Index Searches')::int AS index_searches,
       (p ->> 'Shared Hit Blocks')::int + (p ->> 'Shared Read Blocks')::int AS pages_touched
FROM bpt_pg18_plan('SELECT id FROM bpt_pg18 WHERE id = ANY (ARRAY(SELECT g * 200 FROM generate_series(1, 5000) g)::bigint[])') p;

-- @A [valor < 15000]  e menos páginas que as 15.001 do PostgreSQL 16 para a mesma consulta
SELECT (p ->> 'Shared Hit Blocks')::int + (p ->> 'Shared Read Blocks')::int AS pages_touched
FROM bpt_pg18_plan('SELECT id FROM bpt_pg18 WHERE id = ANY (ARRAY(SELECT g * 200 FROM generate_series(1, 5000) g)::bigint[])') p;
