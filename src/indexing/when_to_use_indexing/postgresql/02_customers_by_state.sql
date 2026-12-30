-- Quando usar índice · PostgreSQL · 02: seletividade manda (clientes por estado)
--
-- wi_customers tem 1.000.000 de clientes e um índice em state. Quase todos
-- estão na Califórnia. O mesmo índice é ignorado para 'CA' (a tabela
-- inteira) e usado para 'TX' (3 linhas) e 'FL' (1 linha).
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/indexing/when_to_use_indexing/postgresql/02_customers_by_state.sql

\ir _helpers.sql

\echo '== 1. antes de criar (ou julgar) um índice: a distribuição real dos valores =='
\pset tuples_only off
SELECT state, count(*) AS rows FROM wi_customers GROUP BY state ORDER BY rows DESC;
-- O que o ANALYZE guardou para o planner (amostra, não contagem exata):
SELECT n_distinct, most_common_vals, most_common_freqs
FROM pg_stats WHERE tablename = 'wi_customers' AND attname = 'state';
\pset tuples_only on

\echo '== 2. state = ''CA'': 999.996 de 1.000.000 =='
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS)
SELECT * FROM wi_customers WHERE state = 'CA';
SELECT wi_check(wi_plan($$SELECT * FROM wi_customers WHERE state = 'CA'$$) ~ '^Seq Scan on wi_customers',
                'CA: seq scan, o índice em state é ignorado');

\echo '== 3. state = ''TX'': 3 linhas =='
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS)
SELECT * FROM wi_customers WHERE state = 'TX';
SELECT wi_check(wi_plan($$SELECT * FROM wi_customers WHERE state = 'TX'$$) ~ '^Index Scan using wi_customers_state_idx',
                'TX: o mesmo índice agora é usado');

\echo '== 4. state = ''FL'': 1 linha, com e sem o índice =='
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS)
SELECT * FROM wi_customers WHERE state = 'FL';
SELECT wi_pages($$SELECT * FROM wi_customers WHERE state = 'FL'$$) AS idx_pages \gset
SELECT wi_ms($$SELECT * FROM wi_customers WHERE state = 'FL'$$)    AS idx_ms    \gset
-- Só para comparar: a mesma busca sem poder usar índice.
SET enable_indexscan = off;
SET enable_bitmapscan = off;
SET max_parallel_workers_per_gather = 0;
SELECT wi_pages($$SELECT * FROM wi_customers WHERE state = 'FL'$$) AS seq_pages \gset
SELECT wi_ms($$SELECT * FROM wi_customers WHERE state = 'FL'$$)    AS seq_ms    \gset
RESET enable_indexscan;
RESET enable_bitmapscan;
RESET max_parallel_workers_per_gather;
\echo '   pelo índice: ' :idx_pages 'páginas lidas, ' :idx_ms 'ms'
\echo '   seq scan:    ' :seq_pages 'páginas lidas, ' :seq_ms 'ms'
\echo '   (tempo: mediana de 3 execuções, com a tabela em cache; varia de máquina para máquina)'
SELECT wi_check(:idx_pages <= 5 AND :seq_pages > 1000 * :idx_pages,
                'FL: o índice lê milhares de vezes menos páginas que a varredura');

\echo '== 5. o preço: o índice guarda 1.000.000 de entradas para servir 4 linhas =='
\pset tuples_only off
SELECT pg_size_pretty(pg_relation_size('wi_customers'))           AS table_size,
       pg_size_pretty(pg_relation_size('wi_customers_state_idx')) AS state_index_size;
\pset tuples_only on
SELECT wi_check(pg_relation_size('wi_customers_state_idx') > 1024 * 1024,
                'mais de 1 MB de índice, mantido em toda escrita, e 999.996 entradas nunca são usadas');

\echo '== 6. e isso com a deduplicação do B-tree, que compacta chaves repetidas =='
CREATE INDEX wi_customers_state_nodedup_idx ON wi_customers (state) WITH (deduplicate_items = off);
\pset tuples_only off
SELECT pg_size_pretty(pg_relation_size('wi_customers_state_idx'))         AS with_deduplication,
       pg_size_pretty(pg_relation_size('wi_customers_state_nodedup_idx')) AS without_deduplication;
\pset tuples_only on
SELECT wi_check(pg_relation_size('wi_customers_state_nodedup_idx') > 2 * pg_relation_size('wi_customers_state_idx'),
                'sem deduplicação, o mesmo índice ocuparia mais que o dobro');
DROP INDEX wi_customers_state_nodedup_idx;
