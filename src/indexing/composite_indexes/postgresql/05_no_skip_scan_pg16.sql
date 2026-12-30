-- Índices compostos · PostgreSQL · 05: no PostgreSQL 16 não existe skip scan
--
-- Skip scan é usar um índice composto sem filtrar pela primeira coluna,
-- pulando de valor em valor dela. O PostgreSQL só tem isso a partir da versão
-- 18 (exemplo 06). No 16, a consulta que não filtra pela primeira coluna não
-- consegue descer na árvore: ou vira seq scan, ou percorre o índice inteiro
-- (quando o índice sozinho responde a consulta e é menor que a tabela).
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/indexing/composite_indexes/postgresql/05_no_skip_scan_pg16.sql

\ir _helpers.sql
SELECT ci_drop_indexes('ci_orders') \g /dev/null
CREATE INDEX ci_orders_status_created_idx ON ci_orders (status, created_at);

\echo '== 1. índice (status, created_at), filtro só em created_at (um dia): status tem 4 valores distintos =='
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS)
SELECT * FROM ci_orders WHERE created_at >= '2026-06-01' AND created_at < '2026-06-02';
SELECT ci_check(ci_plan($$SELECT * FROM ci_orders WHERE created_at >= '2026-06-01' AND created_at < '2026-06-02'$$) ~ 'Seq Scan on ci_orders',
                'PostgreSQL 16: seq scan; o índice (status, created_at) não é usado');
SELECT ci_pages($$SELECT * FROM ci_orders WHERE created_at >= '2026-06-01' AND created_at < '2026-06-02'$$) AS seq_pages \gset

\echo '== 2. a mesma faixa com count(*), que pode ser respondido só pelo índice =='
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS)
SELECT count(*) FROM ci_orders WHERE created_at >= '2026-06-01' AND created_at < '2026-06-02';
SELECT ci_pages($$SELECT count(*) FROM ci_orders WHERE created_at >= '2026-06-01' AND created_at < '2026-06-02'$$) AS count_pages \gset
SELECT '   páginas lidas: ' || :count_pages || ' | o índice inteiro tem ' || pg_relation_size('ci_orders_status_created_idx') / 8192 || ' páginas';
SELECT ci_check(:count_pages >= pg_relation_size('ci_orders_status_created_idx') / 8192,
                'PostgreSQL 16: sem skip scan, nenhum plano lê menos páginas que o índice inteiro tem');
