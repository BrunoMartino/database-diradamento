-- Índices compostos · PostgreSQL · 01: a consulta quente, com dois índices simples e com o composto
--
-- "Os últimos 20 pedidos pagos de um cliente":
--
--   SELECT id, total, created_at FROM ci_orders
--   WHERE customer_id = 42 AND status = 'paid'
--   ORDER BY created_at DESC LIMIT 20;
--
-- Com um índice só em customer_id e outro só em status, o banco usa um, filtra
-- o resto na tabela e ordena no final. Com (customer_id, status, created_at)
-- ele desce uma vez até o trecho exato e lê 20 entradas já em ordem.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/indexing/composite_indexes/postgresql/01_hot_query.sql

\ir _helpers.sql
SELECT ci_drop_indexes('ci_orders') \g /dev/null

\echo '== A. dois índices simples: (customer_id) e (status) =='
CREATE INDEX ci_orders_customer_idx ON ci_orders (customer_id);
CREATE INDEX ci_orders_status_idx ON ci_orders (status);
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT id, total, created_at FROM ci_orders
WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20;
SELECT ci_plan($$SELECT id, total, created_at FROM ci_orders WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20$$) AS plan_a \gset
SELECT ci_pages($$SELECT id, total, created_at FROM ci_orders WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20$$) AS pages_a \gset
SELECT ci_check(:'plan_a' ~ 'ci_orders_customer_idx' AND :'plan_a' ~ 'Filter: \(status' AND :'plan_a' !~ 'ci_orders_status_idx',
                'A: usa o índice de customer_id, confere o status na tabela e ignora o índice de status');
SELECT ci_check(:'plan_a' ~ 'Sort', 'A: e ainda ordena no final (Sort)');

\echo '== B. um índice composto (customer_id, status, created_at) =='
SELECT ci_drop_indexes('ci_orders') \g /dev/null
CREATE INDEX ci_orders_customer_status_created_idx ON ci_orders (customer_id, status, created_at);
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT id, total, created_at FROM ci_orders
WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20;
SELECT ci_plan($$SELECT id, total, created_at FROM ci_orders WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20$$) AS plan_b \gset
SELECT ci_pages($$SELECT id, total, created_at FROM ci_orders WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20$$) AS pages_b \gset
SELECT ci_check(:'plan_b' ~ 'Index Scan Backward using ci_orders_customer_status_created_idx',
                'B: uma descida no composto, lido de trás para frente');
SELECT ci_check(:'plan_b' !~ 'Sort|Filter', 'B: sem Sort e sem Filter; o LIMIT para na vigésima entrada');

\echo '   páginas lidas: A (dois simples)' :pages_a '| B (composto)' :pages_b
SELECT ci_check(:pages_b < :pages_a, 'o composto lê menos páginas para a mesma resposta');
