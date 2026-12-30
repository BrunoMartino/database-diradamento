-- Índices parciais · PostgreSQL · 01: tamanho e plano, índice cheio × índice parcial
--
-- Mesma tabela, mesma consulta quente (os pedidos ativos), três situações:
-- sem índice em status, com o índice cheio em (status) e com o índice
-- parcial do tema. Prova que o parcial guarda só as 10.000 linhas ativas,
-- que a consulta quente lê as mesmas páginas pelos dois índices e que
-- nenhum dos dois serve para os 99% concluídos.
--
-- Pressupõe: 00_setup.sql
-- Rodar: tools/run src/indexing/partial_indexes/postgresql/01_size_and_plan.sql

\ir _helpers.sql
DROP INDEX IF EXISTS pi_orders_status_full, pi_orders_status_active;

\echo
\echo '== 1. Sem índice em status: a consulta quente varre a tabela inteira =='
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT * FROM pi_orders WHERE status = 'active';
SELECT pi_check(pi_plan($$SELECT * FROM pi_orders WHERE status = 'active'$$) ~ 'Seq Scan on pi_orders',
                'sem índice: Seq Scan para achar 10.000 linhas em 1.000.000');
SELECT pi_pages($$SELECT * FROM pi_orders WHERE status = 'active'$$) AS pages \gset no_index_
SELECT pi_check(:no_index_pages = pg_relation_size('pi_orders') / 8192,
                'páginas lidas = todas as páginas da tabela (' || :no_index_pages || ')');

\echo
\echo '== 2. Índice cheio em (status): 1.000.000 de entradas =='
CREATE INDEX pi_orders_status_full ON pi_orders (status);
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT * FROM pi_orders WHERE status = 'active';
SELECT pi_check(pi_plan($$SELECT * FROM pi_orders WHERE status = 'active'$$) ~ 'Index Scan using pi_orders_status_full',
                'ativos (1%): o planner usa o índice cheio');
SELECT pi_pages($$SELECT * FROM pi_orders WHERE status = 'active'$$) AS pages \gset full_

\echo
\echo '-- os concluídos (99%) não ganham nada: o planner ignora o índice'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT * FROM pi_orders WHERE status = 'completed';
SELECT pi_check(pi_plan($$SELECT * FROM pi_orders WHERE status = 'completed'$$) ~ '^Seq Scan on pi_orders',
                'concluídos (99%): Seq Scan; 990.000 entradas do índice cheio não servem a consulta nenhuma');

\echo
\echo '== 3. Índice parcial: só as linhas ativas entram na B-tree =='
CREATE INDEX pi_orders_status_active ON pi_orders (status) WHERE status = 'active';

\pset tuples_only off
SELECT c.relname                                AS index,
       pi_index_entries(c.oid)                  AS entries,
       c.relpages                               AS pages,
       pg_size_pretty(pg_relation_size(c.oid))  AS size
FROM pg_class c
WHERE c.relname IN ('pi_orders_status_full', 'pi_orders_status_active')
ORDER BY c.relname DESC;
\pset tuples_only on
SELECT pi_check(pi_index_entries('pi_orders_status_active') = 10000
                AND pi_index_entries('pi_orders_status_full') = 1000000,
                'parcial: 10.000 entradas; cheio: 1.000.000');
SELECT pi_check(pg_relation_size('pi_orders_status_active') * 50 < pg_relation_size('pi_orders_status_full'),
                'o parcial é mais de 50 vezes menor que o cheio');

\echo
\echo '-- com os dois índices disponíveis, o planner prefere o parcial'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT * FROM pi_orders WHERE status = 'active';
SELECT pi_check(pi_plan($$SELECT * FROM pi_orders WHERE status = 'active'$$) ~ 'Index Scan using pi_orders_status_active',
                'ativos: Index Scan pelo índice parcial');
SELECT pi_pages($$SELECT * FROM pi_orders WHERE status = 'active'$$) AS pages \gset partial_

\echo
\echo '== 4. A mesma leitura, em páginas de 8 kB =='
\pset tuples_only off
SELECT :no_index_pages AS no_index, :full_pages AS full_index, :partial_pages AS partial_index;
\pset tuples_only on
SELECT pi_check(:partial_pages <= :full_pages AND :full_pages - :partial_pages <= 3,
                'ler os ativos custa praticamente o mesmo pelos dois índices (diferença de até 3 páginas)');
SELECT pi_check(:full_pages * 20 < :no_index_pages,
                'e os dois leem mais de 20 vezes menos páginas que a tabela sem índice');

\echo
\echo '== 5. Só com o parcial: o que não casa com o WHERE do índice não o usa =='
DROP INDEX pi_orders_status_full;
SELECT pi_check(pi_plan($$SELECT * FROM pi_orders WHERE status = 'completed'$$) ~ '^Seq Scan on pi_orders',
                'status = ''completed'': Seq Scan (as linhas concluídas nem estão no índice)');
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT * FROM pi_orders WHERE status IN ('active', 'cancelled');
SELECT pi_check(pi_plan($$SELECT * FROM pi_orders WHERE status IN ('active', 'cancelled')$$) !~ 'pi_orders_status_active',
                'status IN (''active'', ''cancelled''): Seq Scan; o filtro pede mais do que o índice guarda');

\echo
\echo '-- contar os ativos nem visita a tabela (index-only scan)'
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT count(*) FROM pi_orders WHERE status = 'active';
SELECT pi_check(pi_plan($$SELECT count(*) FROM pi_orders WHERE status = 'active'$$) ~ 'Index Only Scan using pi_orders_status_active',
                'count(*) dos ativos: Index Only Scan no índice parcial');

DROP INDEX pi_orders_status_active;
