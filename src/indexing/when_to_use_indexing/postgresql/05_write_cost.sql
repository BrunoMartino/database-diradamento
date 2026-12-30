-- Quando usar índice · PostgreSQL · 05: quanto cada índice custa na escrita, e o que ele devolve na leitura
--
-- Mede a regra "todo índice custa na escrita, mas é ínfimo comparado ao custo
-- de leitura". wi_orders começa com 500.000 linhas e recebe três lotes de
-- 100.000 linhas, um INSERT por lote, com 0, 1, 3 e 7 índices secundários
-- (a chave primária existe sempre). O tempo é a mediana dos três lotes.
-- Depois, a leitura: buscar os pedidos de um cliente com e sem o índice.
--
-- Registros de WAL e tamanho dos índices não dependem da carga da máquina;
-- o tempo depende, e está aqui para dar ordem de grandeza.
--
-- Rodar: tools/run src/indexing/when_to_use_indexing/postgresql/05_write_cost.sql

\ir _helpers.sql

DROP TABLE IF EXISTS wi_write_cost;
CREATE TABLE wi_write_cost (
    indexes     int PRIMARY KEY,   -- índices secundários na tabela
    insert_ms   numeric,           -- mediana de 3 inserts de 100.000 linhas
    wal_records bigint,            -- registros de WAL gerados por um insert de 100.000 linhas
    wal_mb      numeric,           -- volume de WAL gerado pelo mesmo insert
    indexes_mb  numeric            -- tamanho dos índices secundários com 800.000 linhas
);

CREATE OR REPLACE FUNCTION wi_measure_insert(n_indexes int) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
    cols  text[] := ARRAY['customer_id', 'seller_id', 'product_id', 'created_on', 'region', 'status', 'channel'];
    plan  json;
    times numeric[] := '{}';
BEGIN
    PERFORM wi_orders_build(500000);
    FOR i IN 1..n_indexes LOOP
        EXECUTE format('CREATE INDEX %I ON wi_orders (%I)', 'wi_orders_' || cols[i] || '_idx', cols[i]);
    END LOOP;
    FOR batch IN 0..2 LOOP
        EXECUTE format('EXPLAIN (ANALYZE, WAL, TIMING OFF, FORMAT JSON)
                        INSERT INTO wi_orders SELECT * FROM wi_orders_rows(%s, %s)',
                       500001 + batch * 100000, 600000 + batch * 100000) INTO plan;
        times := times || (plan -> 0 ->> 'Execution Time')::numeric;
    END LOOP;
    INSERT INTO wi_write_cost
    SELECT n_indexes,
           round((SELECT t FROM unnest(times) t ORDER BY t OFFSET 1 LIMIT 1)),
           (plan -> 0 -> 'Plan' ->> 'WAL Records')::bigint,
           round((plan -> 0 -> 'Plan' ->> 'WAL Bytes')::numeric / 1024 / 1024, 1),
           round((SELECT coalesce(sum(pg_relation_size(indexrelid)), 0)
                  FROM pg_index
                  WHERE indrelid = 'wi_orders'::regclass AND NOT indisprimary) / 1024.0 / 1024, 1);
END $$;

\echo '== 1. inserts de 100.000 linhas numa tabela de 500.000, com 0, 1, 3 e 7 índices secundários =='
SELECT wi_measure_insert(0) \g /dev/null
SELECT wi_measure_insert(1) \g /dev/null
SELECT wi_measure_insert(3) \g /dev/null
SELECT wi_measure_insert(7) \g /dev/null
\pset tuples_only off
SELECT indexes, insert_ms, wal_records, wal_mb, indexes_mb,
       round(insert_ms / first_value(insert_ms) OVER (ORDER BY indexes), 1) AS times_slower,
       round((insert_ms - first_value(insert_ms) OVER (ORDER BY indexes)) * 1000 / 100000, 2) AS extra_us_per_row
FROM wi_write_cost ORDER BY indexes;
\pset tuples_only on
SELECT wi_check((SELECT bool_and(wal_records > prev)
                 FROM (SELECT wal_records, lag(wal_records) OVER (ORDER BY indexes) AS prev FROM wi_write_cost) w
                 WHERE prev IS NOT NULL),
                'cada índice a mais gera mais registros de WAL no mesmo insert');
SELECT wi_check((SELECT wal_records FROM wi_write_cost WHERE indexes = 7)
                >= 4 * (SELECT wal_records FROM wi_write_cost WHERE indexes = 0),
                'com 7 índices o insert grava pelo menos 4 vezes mais registros de WAL que sem nenhum');

\echo '== 2. o que o índice devolve: pedidos de um cliente (40 linhas de 800.000) =='
-- A tabela está com os 7 índices do último cenário.
ANALYZE wi_orders;
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM wi_orders WHERE customer_id = 4242;
SELECT wi_pages($$SELECT * FROM wi_orders WHERE customer_id = 4242$$) AS idx_pages \gset
SELECT wi_ms($$SELECT * FROM wi_orders WHERE customer_id = 4242$$)    AS idx_ms    \gset
DROP INDEX wi_orders_customer_id_idx;
SET max_parallel_workers_per_gather = 0;
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM wi_orders WHERE customer_id = 4242;
SELECT wi_pages($$SELECT * FROM wi_orders WHERE customer_id = 4242$$) AS seq_pages \gset
SELECT wi_ms($$SELECT * FROM wi_orders WHERE customer_id = 4242$$)    AS seq_ms    \gset
RESET max_parallel_workers_per_gather;
\echo '   com o índice em customer_id: ' :idx_pages 'páginas lidas, ' :idx_ms 'ms'
\echo '   sem o índice (seq scan):     ' :seq_pages 'páginas lidas, ' :seq_ms 'ms'
\echo '   (tempo: mediana de 3 execuções, com a tabela em cache; varia de máquina para máquina)'
SELECT wi_check(:seq_pages > 100 * :idx_pages, 'sem o índice, a mesma leitura toca mais de 100 vezes mais páginas');
