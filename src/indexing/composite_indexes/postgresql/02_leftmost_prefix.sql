-- Índices compostos · PostgreSQL · 02: a tabela "o índice atende?", linha por linha
--
-- Com o índice (customer_id, status, created_at), cada combinação de filtro
-- recebe um plano. O que decide é se as colunas filtradas formam um prefixo à
-- esquerda da chave.
--
-- Os casos 4a e 4b usam o cliente 0 (100.050 pedidos) e count(*), que se resolve
-- só no índice: assim a contagem de páginas mostra o tamanho do trecho percorrido.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/indexing/composite_indexes/postgresql/02_leftmost_prefix.sql

\ir _helpers.sql
SELECT ci_drop_indexes('ci_orders') \g /dev/null
CREATE INDEX ci_orders_customer_status_created_idx ON ci_orders (customer_id, status, created_at);

\echo '== 1. customer_id: prefixo =='
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM ci_orders WHERE customer_id = 42;
SELECT ci_check(ci_plan($$SELECT * FROM ci_orders WHERE customer_id = 42$$)
                ~ 'ci_orders_customer_status_created_idx(.|\n)*Index Cond: \(customer_id = 42\)',
                '1: atende; customer_id delimita o trecho do índice');

\echo '== 2. customer_id + status: prefixo =='
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM ci_orders WHERE customer_id = 42 AND status = 'paid';
SELECT ci_check(ci_plan($$SELECT * FROM ci_orders WHERE customer_id = 42 AND status = 'paid'$$)
                ~ 'Index Cond: \(\(customer_id = 42\) AND \(status = ''paid''::text\)\)',
                '2: atende; as duas colunas delimitam o trecho');

\echo '== 3. customer_id + status + created_at: a chave inteira (faixa e ORDER BY) =='
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM ci_orders
WHERE customer_id = 42 AND status = 'paid' AND created_at >= '2026-06-01'
ORDER BY created_at;
SELECT ci_plan($$SELECT * FROM ci_orders WHERE customer_id = 42 AND status = 'paid' AND created_at >= '2026-06-01' ORDER BY created_at$$) AS plan_3 \gset
SELECT ci_check(:'plan_3' ~ '^Index Scan using ci_orders_customer_status_created_idx' AND :'plan_3' ~ 'created_at >=' AND :'plan_3' !~ 'Sort',
                '3: atende; a faixa em created_at entra na condição do índice e o ORDER BY sai de graça');

\echo '== 4a. cliente grande, chave inteira: customer_id = 0 + status + faixa de created_at =='
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS)
SELECT count(*) FROM ci_orders WHERE customer_id = 0 AND status = 'paid' AND created_at >= '2026-12-31';
SELECT ci_pages($$SELECT count(*) FROM ci_orders WHERE customer_id = 0 AND status = 'paid' AND created_at >= '2026-12-31'$$) AS pages_full \gset

\echo '== 4b. o mesmo cliente, sem o status: customer_id = 0 + faixa de created_at =='
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS)
SELECT count(*) FROM ci_orders WHERE customer_id = 0 AND created_at >= '2026-12-31';
SELECT ci_plan($$SELECT count(*) FROM ci_orders WHERE customer_id = 0 AND created_at >= '2026-12-31'$$) AS plan_gap \gset
SELECT ci_pages($$SELECT count(*) FROM ci_orders WHERE customer_id = 0 AND created_at >= '2026-12-31'$$) AS pages_gap \gset
SELECT ci_check(:'plan_gap' ~ 'Index Cond: \(\(customer_id = 0\) AND \(created_at >=' AND :'plan_gap' !~ 'Filter',
                '4: atende em parte; created_at aparece como condição do índice, conferida entrada por entrada...');
\echo '   páginas de índice lidas: com o status (chave inteira)' :pages_full '| sem o status' :pages_gap
SELECT ci_check(:pages_gap > 20 * :pages_full,
                '4: ...mas não estreita o trecho: sem o status, o banco percorre todas as entradas do cliente');

\echo '== 5. só status: não é prefixo =='
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM ci_orders WHERE status = 'pending';
SELECT ci_check(ci_plan($$SELECT * FROM ci_orders WHERE status = 'pending'$$) ~ 'Seq Scan on ci_orders'
                AND ci_plan($$SELECT * FROM ci_orders WHERE status = 'pending'$$) !~ 'ci_orders_customer_status_created_idx',
                '5: não atende; seq scan');

\echo '== 6. só created_at: não é prefixo =='
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM ci_orders WHERE created_at >= '2026-06-01' AND created_at < '2026-06-02';
SELECT ci_check(ci_plan($$SELECT * FROM ci_orders WHERE created_at >= '2026-06-01' AND created_at < '2026-06-02'$$) ~ 'Seq Scan on ci_orders'
                AND ci_plan($$SELECT * FROM ci_orders WHERE created_at >= '2026-06-01' AND created_at < '2026-06-02'$$) !~ 'ci_orders_customer_status_created_idx',
                '6: não atende; seq scan');
