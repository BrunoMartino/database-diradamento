-- EXPLAIN ANALYZE · PostgreSQL · 05: BUFFERS, as páginas tocadas
--
-- EXPLAIN (ANALYZE, BUFFERS) mostra quantas páginas de 8 kB cada nó tocou:
-- "shared hit" já estavam na memória do PostgreSQL, "shared read" vieram
-- de fora (do cache do sistema operacional ou do disco). O tempo muda de
-- uma execução para outra; o número de páginas não. No PostgreSQL 16,
-- BUFFERS precisa ser pedido (no 18 vem junto com ANALYZE: exemplo 08).
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain_analyze/postgresql/05_buffers.sql

-- Sem pedir, não há linha "Buffers" no 16.
EXPLAIN ANALYZE SELECT * FROM grades WHERE id <= 10;

SELECT perf_check(NOT (perf_plan('SELECT * FROM grades WHERE id <= 10', 'ANALYZE') -> 'Plan' ? 'Shared Hit Blocks'),
                  'PostgreSQL 16: EXPLAIN ANALYZE sem BUFFERS não conta páginas');

-- Preparação: para a primeira medição começar fria, uma leitura da tabela
-- inteira pelos buffers comuns expulsa da memória as páginas da faixa que
-- será consultada. (Seq Scan não serve para isso: em tabela grande ele usa
-- um anel pequeno de buffers, justamente para não esvaziar o cache.)
SET enable_seqscan = off;
SET max_parallel_workers_per_gather = 0;
SELECT count(name) AS rows_read FROM grades WHERE g >= 0;
RESET enable_seqscan;
RESET max_parallel_workers_per_gather;

-- A mesma query duas vezes.
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM grades WHERE id BETWEEN 5000000 AND 5100000;
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM grades WHERE id BETWEEN 5000000 AND 5100000;

SELECT perf_check((p ->> 'Shared Hit Blocks')::int = 1110 AND (p ->> 'Shared Read Blocks')::int = 0,
                  'repetida: as mesmas 1110 páginas, agora todas em memória (shared hit=1110)')
FROM (SELECT perf_plan('SELECT * FROM grades WHERE id BETWEEN 5000000 AND 5100000', 'ANALYZE, BUFFERS') -> 'Plan' AS p) AS plan;
