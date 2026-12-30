-- Quando usar índice · MySQL · 02: seletividade manda (clientes por estado)
--
-- wi_customers tem 1.000.000 de clientes e um índice em state. Quase todos
-- estão na Califórnia. Para 'TX' (3 linhas) e 'FL' (1 linha) o índice resolve
-- a busca lendo 3 e 1 entradas. Para 'CA' (a tabela inteira) ele não ajuda
-- em nada, e no MySQL 8.4 ainda atrapalha: o otimizador usa o índice mesmo
-- assim, e a consulta fica mais lenta que o full scan.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/indexing/when_to_use_indexing/mysql/02_customers_by_state.sql

source src/indexing/when_to_use_indexing/mysql/_helpers.sql

SELECT '== 1. antes de criar (ou julgar) um índice: a distribuição real dos valores ==' AS '';
SELECT state, COUNT(*) AS `rows` FROM wi_customers GROUP BY state ORDER BY `rows` DESC;
-- O que o InnoDB guarda como estatística do índice: só a cardinalidade (valores distintos), não a distribuição.
SELECT index_name, stat_name, stat_value, stat_description
FROM mysql.innodb_index_stats
WHERE database_name = 'lab' AND table_name = 'wi_customers'
  AND index_name = 'wi_customers_state_idx' AND stat_name IN ('n_diff_pfx01', 'size');

SELECT '== 2. state = ''TX'': 3 linhas ==' AS '';
EXPLAIN SELECT * FROM wi_customers WHERE state = 'TX';
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM wi_customers WHERE state = 'TX';
CALL wi_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'ref'
              AND JSON_VALUE(@plan, '$.query_block.table.rows_examined_per_scan') = 3,
              'TX: índice usado (ref), 3 linhas estimadas e 3 reais');

SELECT '== 3. state = ''FL'': 1 linha, com e sem o índice ==' AS '';
EXPLAIN ANALYZE SELECT * FROM wi_customers WHERE state = 'FL';
EXPLAIN ANALYZE SELECT * FROM wi_customers IGNORE INDEX (wi_customers_state_idx) WHERE state = 'FL';
-- Contadores Handler_read_* da sessão: quantas entradas de índice e linhas o InnoDB leu.
FLUSH STATUS;
SELECT COUNT(name) INTO @wi_sink FROM wi_customers WHERE state = 'FL';
SELECT SUM(variable_value) INTO @idx_rows_read FROM performance_schema.session_status
WHERE variable_name IN ('Handler_read_key', 'Handler_read_next', 'Handler_read_rnd_next');
FLUSH STATUS;
SELECT COUNT(name) INTO @wi_sink FROM wi_customers IGNORE INDEX (wi_customers_state_idx) WHERE state = 'FL';
SELECT SUM(variable_value) INTO @scan_rows_read FROM performance_schema.session_status
WHERE variable_name IN ('Handler_read_key', 'Handler_read_next', 'Handler_read_rnd_next');
CALL wi_time('SELECT COUNT(name) INTO @wi_sink FROM wi_customers WHERE state = ''FL''');
SET @idx_ms = @wi_ms;
CALL wi_time('SELECT COUNT(name) INTO @wi_sink FROM wi_customers IGNORE INDEX (wi_customers_state_idx) WHERE state = ''FL''');
SET @scan_ms = @wi_ms;
SELECT 'pelo índice' AS plano, @idx_rows_read AS leituras_de_linha_ou_chave, @idx_ms AS ms_mediana_de_3
UNION ALL
SELECT 'full scan (IGNORE INDEX)', @scan_rows_read, @scan_ms;
CALL wi_check(@idx_rows_read <= 3 AND @scan_rows_read >= 1000000,
              'FL: o índice faz no máximo 3 leituras; o full scan lê 1.000.000 de linhas');

SELECT '== 4. state = ''CA'': 999.996 de 1.000.000 ==' AS '';
EXPLAIN SELECT * FROM wi_customers WHERE state = 'CA';
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM wi_customers WHERE state = 'CA';
SET @ca_access = JSON_VALUE(@plan, '$.query_block.table.access_type');
SET @ca_rows = JSON_VALUE(@plan, '$.query_block.table.rows_examined_per_scan');
CALL wi_check(@ca_access = 'ref' AND CAST(@ca_rows AS UNSIGNED) < 600000,
              'CA: o MySQL usa o índice mesmo assim (ref), estimando cerca de metade da tabela');
CALL wi_time('SELECT COUNT(name) INTO @wi_sink FROM wi_customers WHERE state = ''CA''');
SET @idx_ms = @wi_ms;
CALL wi_time('SELECT COUNT(name) INTO @wi_sink FROM wi_customers IGNORE INDEX (wi_customers_state_idx) WHERE state = ''CA''');
SET @scan_ms = @wi_ms;
SELECT 'pelo índice (plano escolhido)' AS plano, @idx_ms AS ms_mediana_de_3
UNION ALL
SELECT 'full scan (IGNORE INDEX)', @scan_ms;

SELECT '== 5. o preço: o índice guarda 1.000.000 de entradas para servir 4 linhas ==' AS '';
SELECT ROUND(stat_value * @@innodb_page_size / 1024 / 1024, 1) AS state_index_mb
FROM mysql.innodb_index_stats
WHERE database_name = 'lab' AND table_name = 'wi_customers'
  AND index_name = 'wi_customers_state_idx' AND stat_name = 'size';
CALL wi_check((SELECT stat_value * @@innodb_page_size FROM mysql.innodb_index_stats
               WHERE database_name = 'lab' AND table_name = 'wi_customers'
                 AND index_name = 'wi_customers_state_idx' AND stat_name = 'size') > 1024 * 1024,
              'mais de 1 MB de índice, mantido em toda escrita, e 999.996 entradas só atrapalham');
