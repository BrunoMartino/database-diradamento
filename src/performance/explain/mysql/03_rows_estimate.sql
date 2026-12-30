-- EXPLAIN · MySQL · 03: rows é estimativa, e serve de atalho
--
-- O rows do EXPLAIN e o TABLE_ROWS do information_schema saem das
-- estatísticas do InnoDB, colhidas por amostragem de poucas páginas do
-- índice (20 por padrão). São bem menos precisas que as do PostgreSQL, mas
-- respondem na hora o que o COUNT(*) responde lendo um índice inteiro.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain/mysql/03_rows_estimate.sql

-- De quantas páginas o InnoDB tira a amostra de cada índice.
SELECT @@innodb_stats_persistent_sample_pages AS sampled_pages;

-- Contagem exata: lê as 10 milhões de entradas de um índice.
SET @started = NOW(6);
SELECT COUNT(*) AS exact_count FROM grades;
SELECT ROUND(TIMESTAMPDIFF(MICROSECOND, @started, NOW(6)) / 1000) AS count_ms;

-- Estimativa da tabela inteira: uma linha do dicionário de dados.
SET @started = NOW(6);
SELECT table_rows AS estimated_count
FROM information_schema.tables
WHERE table_schema = DATABASE() AND table_name = 'grades';
SELECT ROUND(TIMESTAMPDIFF(MICROSECOND, @started, NOW(6)) / 1000) AS estimate_ms;

SELECT perf_check(ABS(CAST(table_rows AS SIGNED) - 10000000) / 10000000 < 0.10 AND table_rows <> 10000000,
                  CONCAT('tabela inteira: estimativa ', table_rows, ' para 10000000 linhas, erro menor que 10%')) AS checked
FROM information_schema.tables
WHERE table_schema = DATABASE() AND table_name = 'grades';

-- Com filtro, a estimativa é rows × filtered do EXPLAIN. Aqui ela erra
-- longe: são poucos valores distintos em g e a amostra é pequena.
EXPLAIN SELECT * FROM grades WHERE g = 50;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM grades WHERE g = 50;
SELECT JSON_VALUE(@plan, '$.query_block.table.rows_produced_per_join') AS estimated_count,
       (SELECT COUNT(*) FROM grades WHERE g = 50)                      AS exact_count;

SELECT perf_check(JSON_VALUE(@plan, '$.query_block.table.rows_produced_per_join') BETWEEN 50000 AND 400000,
                  'g = 50: a estimativa fica na ordem de grandeza certa (entre 50 mil e 400 mil)') AS checked;
