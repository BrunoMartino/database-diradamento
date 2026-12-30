-- Índices compostos · PostgreSQL · 04: direção (ASC/DESC) e covering (INCLUDE)
--
-- Direção: o índice (customer_id, status, created_at) atende ORDER BY nos dois
-- sentidos, lido para frente ou para trás. Só precisa de ASC/DESC na criação
-- quando o ORDER BY mistura direções.
--
-- Covering: se tudo que a consulta pede está no índice, a tabela não é
-- visitada (Index Only Scan). INCLUDE carrega colunas na folha sem que elas
-- entrem na ordenação. No PostgreSQL o índice não traz a chave primária de
-- brinde: se a consulta devolve id, o id também precisa estar no índice.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/indexing/composite_indexes/postgresql/04_direction_and_covering.sql

\ir _helpers.sql
SELECT ci_drop_indexes('ci_orders') \g /dev/null
CREATE INDEX ci_orders_customer_status_created_idx ON ci_orders (customer_id, status, created_at);

\echo '== 1. ORDER BY em uma direção só: o mesmo índice serve para ASC e DESC =='
SELECT ci_plan($$SELECT * FROM ci_orders WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at LIMIT 5$$) AS plan_asc \gset
SELECT ci_plan($$SELECT * FROM ci_orders WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 5$$) AS plan_desc \gset
SELECT ci_check(:'plan_asc' ~ 'Index Scan using ci_orders_customer_status_created_idx' AND :'plan_asc' !~ 'Sort',
                'ORDER BY created_at ASC: Index Scan, sem Sort');
SELECT ci_check(:'plan_desc' ~ 'Index Scan Backward using ci_orders_customer_status_created_idx' AND :'plan_desc' !~ 'Sort',
                'ORDER BY created_at DESC: Index Scan Backward no mesmo índice, sem Sort');

\echo '== 2. ORDER BY com direções misturadas: status ASC, created_at DESC =='
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM ci_orders WHERE customer_id = 0 ORDER BY status ASC, created_at DESC LIMIT 20;
SELECT ci_pages($$SELECT * FROM ci_orders WHERE customer_id = 0 ORDER BY status ASC, created_at DESC LIMIT 20$$) AS mixed_plain \gset
SELECT ci_check(ci_plan($$SELECT * FROM ci_orders WHERE customer_id = 0 ORDER BY status ASC, created_at DESC LIMIT 20$$) ~ 'Sort',
                'índice todo ASC: o plano precisa ordenar');
CREATE INDEX ci_orders_customer_status_created_desc_idx ON ci_orders (customer_id, status ASC, created_at DESC);
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM ci_orders WHERE customer_id = 0 ORDER BY status ASC, created_at DESC LIMIT 20;
SELECT ci_pages($$SELECT * FROM ci_orders WHERE customer_id = 0 ORDER BY status ASC, created_at DESC LIMIT 20$$) AS mixed_declared \gset
SELECT ci_plan($$SELECT * FROM ci_orders WHERE customer_id = 0 ORDER BY status ASC, created_at DESC LIMIT 20$$) AS plan_mixed \gset
SELECT ci_check(:'plan_mixed' ~ 'Index Scan using ci_orders_customer_status_created_desc_idx' AND :'plan_mixed' !~ 'Sort',
                'índice declarado (status ASC, created_at DESC): lê na ordem pedida, sem Sort');
\echo '   páginas lidas: índice todo ASC' :mixed_plain '| índice com a direção declarada' :mixed_declared
DROP INDEX ci_orders_customer_status_created_desc_idx;

\echo '== 3. covering: a consulta quente pede id, total e created_at =='
SELECT ci_pages($$SELECT id, total, created_at FROM ci_orders WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20$$) AS pages_plain \gset
SELECT pg_relation_size('ci_orders_customer_status_created_idx') AS size_plain \gset

\echo '-- INCLUDE (total): total está na folha, mas id não'
SELECT ci_drop_indexes('ci_orders') \g /dev/null
CREATE INDEX ci_orders_covering_total_idx ON ci_orders (customer_id, status, created_at) INCLUDE (total);
SELECT ci_check(ci_plan($$SELECT total, created_at FROM ci_orders WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20$$)
                ~ 'Index Only Scan Backward using ci_orders_covering_total_idx',
                'SELECT total, created_at: Index Only Scan');
SELECT ci_check(ci_plan($$SELECT id, total, created_at FROM ci_orders WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20$$)
                !~ 'Index Only Scan',
                'SELECT id, total, created_at: o id não está no índice, então a tabela é visitada');

\echo '-- INCLUDE (id, total): tudo que a consulta pede está na folha'
SELECT ci_drop_indexes('ci_orders') \g /dev/null
CREATE INDEX ci_orders_covering_idx ON ci_orders (customer_id, status, created_at) INCLUDE (id, total);
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT id, total, created_at FROM ci_orders
WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20;
SELECT ci_plan($$SELECT id, total, created_at FROM ci_orders WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20$$) AS plan_covering \gset
SELECT ci_pages($$SELECT id, total, created_at FROM ci_orders WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20$$) AS pages_covering \gset
SELECT pg_relation_size('ci_orders_covering_idx') AS size_covering \gset
SELECT ci_check(:'plan_covering' ~ 'Index Only Scan Backward using ci_orders_covering_idx'
                AND ci_heap_fetches($$SELECT id, total, created_at FROM ci_orders WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20$$) = 0,
                'Index Only Scan, Heap Fetches: 0: a tabela não foi visitada');
\echo '   páginas lidas: sem covering' :pages_plain '| com INCLUDE (id, total)' :pages_covering
SELECT ci_check(:pages_covering < :pages_plain / 4, 'a consulta quente lê menos de um quarto das páginas');
SELECT '   tamanho do índice: sem INCLUDE ' || pg_size_pretty(:size_plain::bigint)
       || ' | com INCLUDE (id, total) ' || pg_size_pretty(:size_covering::bigint);
SELECT ci_check(:size_covering > :size_plain, 'o preço do covering: o índice fica maior');

\echo '== 4. Index Only Scan depende do mapa de visibilidade (VACUUM) =='
-- Um UPDATE que não muda valor nenhum já cria versões novas das linhas e
-- desmarca as páginas delas no mapa de visibilidade.
UPDATE ci_orders SET total = total WHERE customer_id = 42;
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT id, total, created_at FROM ci_orders
WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20;
SELECT ci_check(ci_plan($$SELECT id, total, created_at FROM ci_orders WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20$$) ~ 'Index Only Scan',
                'depois do UPDATE o plano continua Index Only Scan...');
SELECT ci_heap_fetches($$SELECT id, total, created_at FROM ci_orders WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20$$) AS heap_fetches \gset
SELECT ci_check(:heap_fetches > 0, '...mas com Heap Fetches > 0: as linhas alteradas obrigam a visita à tabela até o próximo VACUUM');
VACUUM ci_orders;
SELECT ci_heap_fetches($$SELECT id, total, created_at FROM ci_orders WHERE customer_id = 42 AND status = 'paid' ORDER BY created_at DESC LIMIT 20$$) AS heap_fetches \gset
SELECT ci_check(:heap_fetches = 0, 'depois do VACUUM: Heap Fetches volta a 0');
