-- Índices parciais · PostgreSQL · 03: a consulta precisa casar com o WHERE do índice
--
-- O planner só usa um índice parcial quando consegue provar, pelo texto da
-- consulta, que toda linha pedida está dentro do índice. Aqui a chave é
-- outra coluna (customer_id) e a condição continua sendo status = 'active':
-- "os pedidos ativos de um cliente". Prova o que casa, o que não casa
-- (inclusive filtro equivalente nos dados e parâmetro de prepared
-- statement), a implicação em faixas, o parcial cobrindo a consulta e o
-- contador que mostra se o índice continua em uso.
--
-- Pressupõe: 00_setup.sql
-- Rodar: tools/run src/indexing/partial_indexes/postgresql/03_query_must_match.sql

\ir _helpers.sql
DROP INDEX IF EXISTS pi_orders_active_customer, pi_orders_big_total, pi_orders_active_customer_cov;

CREATE INDEX pi_orders_active_customer ON pi_orders (customer_id) WHERE status = 'active';

\echo
\echo '== 1. A consulta repete a condição do índice: usa =='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT * FROM pi_orders WHERE customer_id = 4242 AND status = 'active';
SELECT pi_check(pi_plan($$SELECT * FROM pi_orders WHERE customer_id = 4242 AND status = 'active'$$)
                ~ 'Index Scan using pi_orders_active_customer',
                'customer_id = 4242 AND status = ''active'': Index Scan no parcial');
SELECT pi_check(pi_pages($$SELECT * FROM pi_orders WHERE customer_id = 4242 AND status = 'active'$$) <= 5,
                'a busca toca no máximo 5 páginas');

\echo
\echo '== 2. A consulta não cita a condição: não usa =='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT * FROM pi_orders WHERE customer_id = 4242;
SELECT pi_check(pi_plan($$SELECT * FROM pi_orders WHERE customer_id = 4242$$) !~ 'pi_orders_active_customer',
                'só customer_id = 4242: o parcial não serve, a tabela inteira é varrida');

\echo
\echo '== 3. Filtro que dá o mesmo resultado nos dados, mas que o planner não consegue provar: não usa =='
SELECT pi_check(pi_plan($$SELECT * FROM pi_orders WHERE customer_id = 4242 AND status <> 'completed'$$)
                !~ 'pi_orders_active_customer',
                'status <> ''completed'' devolve as mesmas linhas hoje, mas não implica status = ''active''');
SELECT pi_check(pi_plan($$SELECT * FROM pi_orders WHERE customer_id = 4242 AND lower(status) = 'active'$$)
                !~ 'pi_orders_active_customer',
                'lower(status) = ''active'': expressão diferente da do índice, não usa');
SELECT pi_check(pi_plan($$SELECT * FROM pi_orders WHERE customer_id = 4242 AND status IN ('active')$$)
                ~ 'Index Scan using pi_orders_active_customer',
                'status IN (''active''): o planner reduz a status = ''active'' e usa');

\echo
\echo '== 4. Condição em parâmetro de prepared statement =='
PREPARE pi_by_status (int, text) AS SELECT * FROM pi_orders WHERE customer_id = $1 AND status = $2;
PREPARE pi_active    (int)       AS SELECT * FROM pi_orders WHERE customer_id = $1 AND status = 'active';

\echo '-- plan_cache_mode = auto (padrão): o plano é feito com o valor do parâmetro'
EXPLAIN (COSTS OFF) EXECUTE pi_by_status(4242, 'active');
SELECT pi_check(pi_plan($$EXECUTE pi_by_status(4242, 'active')$$) ~ 'Index Scan using pi_orders_active_customer',
                'auto: plano feito sob medida para $2 = ''active'', usa o parcial');
-- Depois de 5 execuções o PostgreSQL considera trocar para o plano genérico.
-- Aqui ele não troca: o genérico (sem o parcial) custa muito mais.
DO $$
BEGIN
    FOR i IN 1..10 LOOP
        EXECUTE $q$EXECUTE pi_by_status(4242, 'active')$q$;
    END LOOP;
END $$;
SELECT pi_check((SELECT generic_plans = 0 AND custom_plans >= 10
                 FROM pg_prepared_statements WHERE name = 'pi_by_status'),
                'auto, depois de mais 10 execuções: nenhuma usou plano genérico');

\echo '-- plano genérico (um só para qualquer valor): $2 pode não ser ''active'''
SET plan_cache_mode = force_generic_plan;
EXPLAIN (COSTS OFF) EXECUTE pi_by_status(4242, 'active');
SELECT pi_check(pi_plan($$EXECUTE pi_by_status(4242, 'active')$$) !~ 'pi_orders_active_customer',
                'genérico com status = $2: não usa o parcial');
SELECT pi_check(pi_plan($$EXECUTE pi_active(4242)$$) ~ 'Index Scan using pi_orders_active_customer',
                'genérico com status = ''active'' escrito na consulta: usa');
RESET plan_cache_mode;
DEALLOCATE pi_by_status;
DEALLOCATE pi_active;

\echo
\echo '== 5. Faixa: a consulta usa o índice se o filtro dela implica o do índice =='
CREATE INDEX pi_orders_big_total ON pi_orders (total) WHERE total > 500;
SELECT pi_check(pi_plan($$SELECT * FROM pi_orders WHERE total > 505$$) ~ 'pi_orders_big_total',
                'total > 505 implica total > 500: usa');
SELECT pi_check(pi_plan($$SELECT * FROM pi_orders WHERE total > 499$$) !~ 'pi_orders_big_total',
                'total > 499 pede linhas que o índice não tem: não usa');
DROP INDEX pi_orders_big_total;

\echo
\echo '== 6. Parcial + covering: INCLUDE leva as colunas pedidas para a folha =='
CREATE INDEX pi_orders_active_customer_cov ON pi_orders (customer_id) INCLUDE (total, created_at)
WHERE status = 'active';
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT customer_id, total, created_at FROM pi_orders WHERE customer_id = 4242 AND status = 'active';
SELECT pi_check(pi_plan($$SELECT customer_id, total, created_at FROM pi_orders
                          WHERE customer_id = 4242 AND status = 'active'$$)
                ~ 'Index Only Scan using pi_orders_active_customer_cov',
                'colunas pedidas estão todas no índice: Index Only Scan, sem visita à tabela');
SELECT pi_check(pi_plan($$SELECT customer_id, total, created_at, status FROM pi_orders
                          WHERE customer_id = 4242 AND status = 'active'$$)
                !~ 'Index Only Scan',
                'pedir status (que só está no WHERE do índice, não na folha) traz a visita à tabela de volta');

\pset tuples_only off
SELECT c.relname AS index, pi_index_entries(c.oid) AS entries, pg_size_pretty(pg_relation_size(c.oid)) AS size
FROM pg_class c
WHERE c.relname IN ('pi_orders_active_customer', 'pi_orders_active_customer_cov', 'pi_orders_pkey')
ORDER BY c.relname;
\pset tuples_only on

\echo
\echo '== 7. O índice parcial ainda está sendo usado? O contador de buscas responde =='
DROP INDEX pi_orders_active_customer_cov;
SELECT pg_stat_force_next_flush() \g /dev/null
SELECT idx_scan AS scans FROM pg_stat_user_indexes WHERE indexrelname = 'pi_orders_active_customer' \gset before_
SELECT count(*) FROM pi_orders WHERE customer_id = 4242 AND status = 'active' \g /dev/null
SELECT count(*) FROM pi_orders WHERE customer_id = 4243 AND status = 'active' \g /dev/null
SELECT count(*) FROM pi_orders WHERE customer_id = 4242 \g /dev/null
SELECT pg_stat_force_next_flush() \g /dev/null
SELECT idx_scan AS scans FROM pg_stat_user_indexes WHERE indexrelname = 'pi_orders_active_customer' \gset after_
\pset tuples_only off
SELECT :before_scans AS idx_scan_before, :after_scans AS idx_scan_after;
\pset tuples_only on
SELECT pi_check(:after_scans - :before_scans = 2,
                'três consultas, duas com a condição: idx_scan subiu 2; a consulta sem cobertura não conta');

DROP INDEX pi_orders_active_customer;
