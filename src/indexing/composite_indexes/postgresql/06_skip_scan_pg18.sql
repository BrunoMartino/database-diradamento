-- servico: postgres18
-- Índices compostos · PostgreSQL 18 · 06: skip scan
--
-- A partir do PostgreSQL 18, o B-tree consegue usar um índice composto sem
-- igualdade na primeira coluna: ele faz uma busca por valor distinto dela
-- (ou das colunas puladas). No EXPLAIN ANALYZE isso aparece como
-- "Index Searches: N", com N maior que 1.
--
-- O que este arquivo mede, com os mesmos dados de ci_orders:
--   1. índice (status, created_at), filtro só em created_at: o 18 usa o índice;
--   2. índice (customer_id, status, created_at), cliente + created_at sem
--      status: o 18 pula de status em status dentro do cliente;
--   3. o mesmo índice, filtro só em status: customer_id tem 20.000 valores
--      distintos para pular, e o planner fica com o seq scan.
--
-- Este arquivo roda no serviço postgres18 e carrega os próprios dados:
--   docker compose up -d --wait postgres18
-- Rodar: tools/run src/indexing/composite_indexes/postgresql/06_skip_scan_pg18.sql

\ir _helpers.sql

CREATE OR REPLACE FUNCTION ci_index_searches(query text) RETURNS int
LANGUAGE plpgsql AS $$
DECLARE
    line text;
BEGIN
    FOR line IN EXECUTE 'EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF) ' || query LOOP
        IF line ~ 'Index Searches: ' THEN
            RETURN (regexp_match(line, 'Index Searches: (\d+)'))[1]::int;
        END IF;
    END LOOP;
    RETURN NULL;
END $$;

SELECT '   ' || version();

DROP TABLE IF EXISTS ci_orders;
CREATE TABLE ci_orders (
    id          int PRIMARY KEY,
    customer_id int NOT NULL,
    status      text NOT NULL,
    total       numeric(10, 2) NOT NULL,
    created_at  timestamp NOT NULL
);
INSERT INTO ci_orders
SELECT g,
       CASE WHEN g > 1000000 THEN 0 ELSE g % 20000 END,
       (ARRAY['paid', 'paid', 'paid', 'paid', 'paid', 'paid', 'shipped', 'shipped', 'pending', 'canceled'])
           [CASE WHEN g > 1000000 THEN g % 10 ELSE (g / 20000) % 10 END + 1],
       (g::bigint * 7907 % 99991) / 100.0,
       timestamp '2026-01-01' + make_interval(mins => (g::bigint * 7919 % 525600)::int)
FROM generate_series(1, 1100000) g;
CREATE INDEX ci_orders_status_created_idx ON ci_orders (status, created_at);
VACUUM ANALYZE ci_orders;

\echo '== 1. índice (status, created_at), filtro só em created_at (um dia) =='
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS)
SELECT * FROM ci_orders WHERE created_at >= '2026-06-01' AND created_at < '2026-06-02';
SELECT ci_plan($$SELECT * FROM ci_orders WHERE created_at >= '2026-06-01' AND created_at < '2026-06-02'$$) AS plan_skip \gset
SELECT ci_index_searches($$SELECT * FROM ci_orders WHERE created_at >= '2026-06-01' AND created_at < '2026-06-02'$$) AS searches \gset
SELECT ci_check(:'plan_skip' ~ 'ci_orders_status_created_idx' AND :'plan_skip' !~ 'Seq Scan',
                'PostgreSQL 18: o índice (status, created_at) é usado sem filtro em status');
SELECT ci_check(:searches > 1, 'Index Searches maior que 1: uma busca por valor de status, em vez de uma descida só');

\echo '== 1b. a mesma faixa com count(*), respondido só pelo índice =='
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS)
SELECT count(*) FROM ci_orders WHERE created_at >= '2026-06-01' AND created_at < '2026-06-02';
SELECT ci_pages($$SELECT count(*) FROM ci_orders WHERE created_at >= '2026-06-01' AND created_at < '2026-06-02'$$) AS skip_pages \gset
SELECT '   páginas lidas: ' || :skip_pages || ' | o índice inteiro tem ' || pg_relation_size('ci_orders_status_created_idx') / 8192
       || ' páginas (no PostgreSQL 16 a mesma consulta lê o índice inteiro: ver 05_no_skip_scan_pg16.sql)';
SELECT ci_check(:skip_pages < pg_relation_size('ci_orders_status_created_idx') / 8192 / 20,
                'o skip scan lê menos de um vigésimo das páginas do índice');
DROP INDEX ci_orders_status_created_idx;

\echo '== 2. índice (customer_id, status, created_at), cliente grande + created_at, sem status =='
CREATE INDEX ci_orders_customer_status_created_idx ON ci_orders (customer_id, status, created_at);
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS)
SELECT count(*) FROM ci_orders WHERE customer_id = 0 AND created_at >= '2026-12-31';
SELECT ci_index_searches($$SELECT count(*) FROM ci_orders WHERE customer_id = 0 AND created_at >= '2026-12-31'$$) AS gap_searches \gset
SELECT ci_pages($$SELECT count(*) FROM ci_orders WHERE customer_id = 0 AND created_at >= '2026-12-31'$$) AS gap_pages \gset
\echo '   Index Searches:' :gap_searches '| páginas de índice lidas:' :gap_pages '(no PostgreSQL 16, a mesma consulta lê o trecho inteiro do cliente: ver 02_leftmost_prefix.sql)'
SELECT ci_check(:gap_searches > 1 AND :gap_pages < 100,
                'o 18 pula de status em status dentro do cliente, em vez de percorrer as 100.050 entradas dele');

\echo '== 3. o mesmo índice, filtro só em status: seriam 20.000 clientes para pular =='
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM ci_orders WHERE status = 'pending';
SELECT ci_check(ci_plan($$SELECT * FROM ci_orders WHERE status = 'pending'$$) ~ 'Seq Scan on ci_orders',
                'pular customer_id não compensa: o planner fica com o seq scan');
