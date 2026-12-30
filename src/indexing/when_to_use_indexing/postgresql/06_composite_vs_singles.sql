-- Quando usar índice · PostgreSQL · 06: um índice composto contra sete índices simples
--
-- Mede a regra "um índice composto é sempre melhor que 7 índices simples" na
-- consulta para a qual o composto foi desenhado:
--
--   SELECT * FROM wi_orders
--   WHERE seller_id = 77 AND status = 'paid'
--   ORDER BY created_on DESC LIMIT 20;
--
-- Cenário A: um índice simples em cada uma das 7 colunas filtráveis.
-- Cenário B: um índice composto (seller_id, status, created_on).
-- Compara tamanho, custo de escrita (insert de 100.000 linhas) e o plano.
-- No fim, o limite da regra: uma consulta fora do prefixo do composto.
--
-- Rodar: tools/run src/indexing/when_to_use_indexing/postgresql/06_composite_vs_singles.sql

\ir _helpers.sql

DROP TABLE IF EXISTS wi_index_sets;
CREATE TABLE wi_index_sets (
    scenario    text PRIMARY KEY,
    indexes_mb  numeric,   -- tamanho dos índices secundários com 600.000 linhas
    insert_ms   numeric,   -- insert de 100.000 linhas (uma execução)
    wal_records bigint,    -- registros de WAL do insert
    hot_pages   bigint,    -- páginas lidas pela consulta quente
    hot_sort    boolean    -- o plano da consulta quente tem Sort?
);

CREATE OR REPLACE FUNCTION wi_measure_set(scenario text) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
    plan json;
    hot  text := $q$SELECT * FROM wi_orders WHERE seller_id = 77 AND status = 'paid'
                   ORDER BY created_on DESC LIMIT 20$q$;
BEGIN
    EXECUTE 'EXPLAIN (ANALYZE, WAL, TIMING OFF, FORMAT JSON)
             INSERT INTO wi_orders SELECT * FROM wi_orders_rows(500001, 600000)' INTO plan;
    ANALYZE wi_orders;
    INSERT INTO wi_index_sets
    SELECT scenario,
           round((SELECT sum(pg_relation_size(indexrelid)) FROM pg_index
                  WHERE indrelid = 'wi_orders'::regclass AND NOT indisprimary) / 1024.0 / 1024, 1),
           round((plan -> 0 ->> 'Execution Time')::numeric),
           (plan -> 0 -> 'Plan' ->> 'WAL Records')::bigint,
           wi_pages(hot),
           wi_plan(hot) ~ 'Sort';
END $$;

\echo '== A. sete índices simples =='
SELECT wi_orders_build(500000) \g /dev/null
CREATE INDEX wi_orders_customer_id_idx ON wi_orders (customer_id);
CREATE INDEX wi_orders_seller_id_idx   ON wi_orders (seller_id);
CREATE INDEX wi_orders_product_id_idx  ON wi_orders (product_id);
CREATE INDEX wi_orders_created_on_idx  ON wi_orders (created_on);
CREATE INDEX wi_orders_region_idx      ON wi_orders (region);
CREATE INDEX wi_orders_status_idx      ON wi_orders (status);
CREATE INDEX wi_orders_channel_idx     ON wi_orders (channel);
SELECT wi_measure_set('A: 7 simples') \g /dev/null
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM wi_orders WHERE seller_id = 77 AND status = 'paid' ORDER BY created_on DESC LIMIT 20;
SELECT wi_check(wi_plan($$SELECT * FROM wi_orders WHERE seller_id = 77 AND status = 'paid' ORDER BY created_on DESC LIMIT 20$$) ~ 'Sort',
                'A: o banco acha as linhas por um (ou dois) dos índices simples e ainda precisa ordenar');
\echo '-- consulta fora do desenho do composto: product_id = 1234'
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM wi_orders WHERE product_id = 1234;
SELECT wi_pages($$SELECT * FROM wi_orders WHERE product_id = 1234$$) AS a_other_pages \gset

\echo '== B. um índice composto (seller_id, status, created_on) =='
SELECT wi_orders_build(500000) \g /dev/null
CREATE INDEX wi_orders_seller_status_created_idx ON wi_orders (seller_id, status, created_on);
SELECT wi_measure_set('B: 1 composto') \g /dev/null
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM wi_orders WHERE seller_id = 77 AND status = 'paid' ORDER BY created_on DESC LIMIT 20;
SELECT wi_check(wi_plan($$SELECT * FROM wi_orders WHERE seller_id = 77 AND status = 'paid' ORDER BY created_on DESC LIMIT 20$$)
                ~ 'Index Scan Backward using wi_orders_seller_status_created_idx',
                'B: uma descida no composto, lido de trás para frente, já na ordem pedida');
SELECT wi_check(wi_plan($$SELECT * FROM wi_orders WHERE seller_id = 77 AND status = 'paid' ORDER BY created_on DESC LIMIT 20$$) !~ 'Sort|Filter',
                'B: sem Sort e sem Filter');
\echo '-- a mesma consulta fora do desenho: product_id = 1234'
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM wi_orders WHERE product_id = 1234;
SELECT wi_pages($$SELECT * FROM wi_orders WHERE product_id = 1234$$) AS b_other_pages \gset

\echo '== comparação =='
\pset tuples_only off
SELECT scenario, indexes_mb, wal_records, insert_ms, hot_pages, hot_sort FROM wi_index_sets ORDER BY scenario;
\pset tuples_only on
\echo '   (insert_ms: uma execução, varia com a carga da máquina; os outros números não dependem de carga)'
SELECT wi_check((SELECT indexes_mb FROM wi_index_sets WHERE scenario LIKE 'A%')
                > (SELECT indexes_mb FROM wi_index_sets WHERE scenario LIKE 'B%'),
                'os 7 simples juntos ocupam mais espaço que o composto (que tem chave de três colunas)');
SELECT wi_check((SELECT wal_records FROM wi_index_sets WHERE scenario LIKE 'A%')
                > 2 * (SELECT wal_records FROM wi_index_sets WHERE scenario LIKE 'B%'),
                'o insert com os 7 simples grava mais que o dobro de registros de WAL');
SELECT wi_check((SELECT hot_pages FROM wi_index_sets WHERE scenario LIKE 'A%')
                > 3 * (SELECT hot_pages FROM wi_index_sets WHERE scenario LIKE 'B%'),
                'a consulta quente lê mais de 3 vezes mais páginas com os 7 simples');
\echo '   consulta por product_id: páginas lidas com os 7 simples' :a_other_pages '| só com o composto' :b_other_pages
SELECT wi_check(:b_other_pages > 10 * :a_other_pages,
                'o limite da regra: fora do prefixo do composto, quem atende é o índice simples da coluna');
