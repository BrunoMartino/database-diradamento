-- EXPLAIN ANALYZE · MySQL · 01: o estimado ao lado do real
--
-- No MySQL o EXPLAIN ANALYZE também executa a query e devolve o plano em
-- árvore (o do FORMAT=TREE) com o medido ao lado do estimado:
--   (cost=... rows=...)                          estimativa
--   (actual time=primeira..última rows=N loops=N)  medido, em milissegundos
-- Como no PostgreSQL, time e rows são média por execução do nó (× loops).
-- Não há linhas de Planning Time nem Execution Time: o tempo total é o
-- "actual time" do nó de cima. Números grandes saem abreviados (10e+6).
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain_analyze/mysql/01_estimated_vs_actual.sql

-- A memória do InnoDB neste laboratório (o padrão da imagem). A tabela e os
-- índices somam cerca de 700 MB: boa parte de cada varredura vem do disco.
SELECT ROUND(@@innodb_buffer_pool_size / 1024 / 1024) AS buffer_pool_mb;

-- Handler_read_rnd_next conta as linhas lidas em varredura de tabela: é a
-- medida de trabalho que não depende da carga da máquina.
FLUSH STATUS;
EXPLAIN ANALYZE SELECT * FROM grades;

SELECT variable_value AS rows_read_by_table_scan
FROM performance_schema.session_status WHERE variable_name = 'Handler_read_rnd_next';
SELECT perf_check((SELECT variable_value FROM performance_schema.session_status
                   WHERE variable_name = 'Handler_read_rnd_next') BETWEEN 10000000 AND 10000001,
                  'a query rodou de verdade: 10 milhões de linhas lidas na varredura') AS checked;

-- loops em join: o nó de dentro roda uma vez por linha do nó de fora.
EXPLAIN ANALYZE
WITH RECURSIVE wanted (id) AS (SELECT 1 UNION ALL SELECT id + 1 FROM wanted WHERE id < 1000)
SELECT * FROM wanted JOIN grades USING (id);

FLUSH STATUS;
WITH RECURSIVE wanted (id) AS (SELECT 1 UNION ALL SELECT id + 1 FROM wanted WHERE id < 1000)
SELECT COUNT(*) AS joined_rows, SUM(g) AS grades_sum FROM wanted JOIN grades USING (id);
SELECT perf_check((SELECT variable_value FROM performance_schema.session_status
                   WHERE variable_name = 'Handler_read_key') >= 1000,
                  'join: pelo menos 1000 buscas por chave, uma por linha de fora (loops=1000)') AS checked;
