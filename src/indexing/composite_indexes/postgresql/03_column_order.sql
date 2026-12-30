-- Índices compostos · PostgreSQL · 03: a ordem das colunas (igualdade, ordenação, faixa)
--
-- Quatro medições sobre as regras de ordem, sempre em páginas lidas:
--   1. entre duas colunas de igualdade, a ordem não muda a consulta que usa as
--      duas; muda quais outras consultas reaproveitam o prefixo;
--   2. coluna do ORDER BY antes da coluna de faixa: o banco lê em ordem e para no LIMIT;
--   3. a exceção: faixa muito seletiva rende mais antes da ordenação;
--   4. com duas faixas, só a primeira estreita o trecho; a segunda é conferida entrada por entrada.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/indexing/composite_indexes/postgresql/03_column_order.sql

\ir _helpers.sql
SELECT ci_drop_indexes('ci_orders') \g /dev/null

\echo '== 1. igualdade + igualdade: (customer_id, status) contra (status, customer_id) =='
CREATE INDEX ci_orders_customer_status_idx ON ci_orders (customer_id, status);
SELECT ci_pages($$SELECT * FROM ci_orders WHERE customer_id = 42 AND status = 'paid'$$) AS both_cs \gset
SELECT ci_pages($$SELECT * FROM ci_orders WHERE customer_id = 42$$)                    AS only_customer_cs \gset
DROP INDEX ci_orders_customer_status_idx;
CREATE INDEX ci_orders_status_customer_idx ON ci_orders (status, customer_id);
SELECT ci_pages($$SELECT * FROM ci_orders WHERE customer_id = 42 AND status = 'paid'$$) AS both_sc \gset
SELECT ci_pages($$SELECT * FROM ci_orders WHERE customer_id = 42$$)                    AS only_customer_sc \gset
SELECT regexp_replace(ci_plan($$SELECT * FROM ci_orders WHERE customer_id = 42$$), '\n(.|\n)*', '') AS only_customer_plan \gset
DROP INDEX ci_orders_status_customer_idx;
\echo '   customer_id = 42 AND status = ''paid'':  (customer_id, status)' :both_cs 'páginas | (status, customer_id)' :both_sc 'páginas'
\echo '   só customer_id = 42:                   (customer_id, status)' :only_customer_cs 'páginas | (status, customer_id)' :only_customer_sc 'páginas [' :only_customer_plan ']'
SELECT ci_check(abs(:both_cs - :both_sc) <= 1,
                'para a consulta com as duas igualdades, a ordem entre elas não muda o custo');
SELECT ci_check(:only_customer_sc > 20 * :only_customer_cs,
                'o que muda é o reaproveitamento: sem customer_id na frente, a consulta só por cliente percorre o índice inteiro');

\echo '== 2. ordenação antes da faixa: status = paid, total >= 500 (metade dos pedidos), ORDER BY created_at DESC LIMIT 20 =='
\echo '-- índice (status, total, created_at): igualdade, FAIXA, ordenação'
CREATE INDEX ci_orders_status_total_created_idx ON ci_orders (status, total, created_at);
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT id, total, created_at FROM ci_orders
WHERE status = 'paid' AND total >= 500 ORDER BY created_at DESC LIMIT 20;
SELECT ci_pages($$SELECT id, total, created_at FROM ci_orders WHERE status = 'paid' AND total >= 500 ORDER BY created_at DESC LIMIT 20$$) AS wide_ers \gset
SELECT ci_pages($$SELECT id, total, created_at FROM ci_orders WHERE status = 'paid' AND total >= 999.8 ORDER BY created_at DESC LIMIT 20$$) AS narrow_ers \gset
SELECT ci_plan($$SELECT id, total, created_at FROM ci_orders WHERE status = 'paid' AND total >= 500 ORDER BY created_at DESC LIMIT 20$$) AS wide_ers_plan \gset
SELECT ci_pages($$SELECT count(*) FROM ci_orders WHERE status = 'paid' AND total >= 500 AND created_at >= '2026-12-31'$$) AS two_ranges_total_first \gset
DROP INDEX ci_orders_status_total_created_idx;

\echo '-- índice (status, created_at, total): igualdade, ORDENAÇÃO, faixa'
CREATE INDEX ci_orders_status_created_total_idx ON ci_orders (status, created_at, total);
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT id, total, created_at FROM ci_orders
WHERE status = 'paid' AND total >= 500 ORDER BY created_at DESC LIMIT 20;
SELECT ci_pages($$SELECT id, total, created_at FROM ci_orders WHERE status = 'paid' AND total >= 500 ORDER BY created_at DESC LIMIT 20$$) AS wide_esr \gset
SELECT ci_pages($$SELECT id, total, created_at FROM ci_orders WHERE status = 'paid' AND total >= 999.8 ORDER BY created_at DESC LIMIT 20$$) AS narrow_esr \gset
SELECT ci_plan($$SELECT id, total, created_at FROM ci_orders WHERE status = 'paid' AND total >= 500 ORDER BY created_at DESC LIMIT 20$$) AS wide_esr_plan \gset
SELECT ci_pages($$SELECT count(*) FROM ci_orders WHERE status = 'paid' AND total >= 500 AND created_at >= '2026-12-31'$$) AS two_ranges_created_first \gset
DROP INDEX ci_orders_status_created_total_idx;

\echo '   total >= 500, páginas lidas:   faixa antes da ordenação' :wide_ers '| ordenação antes da faixa' :wide_esr
SELECT ci_check(:'wide_esr_plan' ~ 'Index Scan Backward using ci_orders_status_created_total_idx' AND :'wide_esr_plan' !~ 'Sort',
                'ordenação antes da faixa: lê o índice na ordem pedida, sem Sort, e para ao completar 20 linhas');
SELECT ci_check(:'wide_ers_plan' ~ 'Sort', 'faixa antes da ordenação: precisa de Sort sobre tudo que a faixa devolve');
SELECT ci_check(:wide_ers > 20 * :wide_esr, 'e lê mais de 20 vezes mais páginas');

\echo '== 3. a exceção: a mesma consulta com faixa muito seletiva (total >= 999.8, 0,01% dos pedidos) =='
\echo '   total >= 999.8, páginas lidas: faixa antes da ordenação' :narrow_ers '| ordenação antes da faixa' :narrow_esr
SELECT ci_check(:narrow_ers < :narrow_esr,
                'com faixa muito seletiva, a faixa antes da ordenação lê menos: são poucas linhas para achar e ordenar');

\echo '== 4. duas faixas: status = paid, total >= 500 (metade) e created_at >= 2026-12-31 (um dia) =='
\echo '   páginas de índice lidas: (status, total, created_at)' :two_ranges_total_first '| (status, created_at, total)' :two_ranges_created_first
SELECT ci_check(:two_ranges_total_first > 50 * :two_ranges_created_first,
                'só a primeira faixa estreita o trecho; por isso a faixa mais seletiva vem primeiro');
