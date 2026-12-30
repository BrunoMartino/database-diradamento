-- Quando usar índice · MySQL · 03: estatística velha no InnoDB
--
-- O mesmo roteiro do PostgreSQL: a tabela nasce com 3 linhas, recebe
-- ANALYZE TABLE e depois uma carga de 3.000.000 de linhas sem atualizar a
-- estatística (STATS_AUTO_RECALC = 0 desliga o recálculo automático só
-- nesta tabela, para o exemplo ser determinístico).
--
-- O que foi medido no MySQL 8.4: o tombo do PostgreSQL não acontece para
-- "coluna = constante". Nesse caso o otimizador não consulta a estatística
-- guardada: ele mergulha no índice (index dive) e conta as entradas na hora.
-- A estatística velha aparece onde o valor não é constante, como num join:
-- ali a estimativa vem da cardinalidade guardada (n_diff_pfx).
--
-- Rodar: tools/run src/indexing/when_to_use_indexing/mysql/03_stale_statistics.sql

source src/indexing/when_to_use_indexing/mysql/_helpers.sql

DROP TABLE IF EXISTS wi_stale;
CREATE TABLE wi_stale (
    id      INT PRIMARY KEY,
    f1      INT NOT NULL,
    status  VARCHAR(10) NOT NULL,
    payload VARCHAR(80) NOT NULL,
    KEY wi_stale_f1_idx (f1),
    KEY wi_stale_status_idx (status)
) ENGINE = InnoDB STATS_AUTO_RECALC = 0;

DROP TABLE IF EXISTS wi_stale_keys;
CREATE TABLE wi_stale_keys (k INT PRIMARY KEY);
INSERT INTO wi_stale_keys VALUES (7), (8), (9), (10), (11);

SELECT '== 1. três linhas e ANALYZE TABLE: a estatística persistente descreve uma tabela de 3 linhas ==' AS '';
INSERT INTO wi_stale VALUES (1, 1, 'pending', 'x'), (2, 2, 'pending', 'x'), (3, 3, 'pending', 'x');
ANALYZE TABLE wi_stale;
SELECT n_rows FROM mysql.innodb_table_stats WHERE database_name = 'lab' AND table_name = 'wi_stale';

SELECT '== 2. carga de 3.000.000 de linhas, sem ANALYZE TABLE: 30 pending, o resto done; 30 linhas por valor de f1 ==' AS '';
SET SESSION cte_max_recursion_depth = 3000000;
INSERT INTO wi_stale
WITH RECURSIVE seq (g) AS (SELECT 4 UNION ALL SELECT g + 1 FROM seq WHERE g < 3000000)
SELECT g, g % 100000, IF(g % 100000 = 0, 'pending', 'done'), REPEAT('x', 60) FROM seq;
SELECT n_rows FROM mysql.innodb_table_stats WHERE database_name = 'lab' AND table_name = 'wi_stale';
SELECT index_name, stat_value AS distinct_values
FROM mysql.innodb_index_stats
WHERE database_name = 'lab' AND table_name = 'wi_stale' AND stat_name = 'n_diff_pfx01';
CALL wi_check((SELECT n_rows FROM mysql.innodb_table_stats WHERE database_name = 'lab' AND table_name = 'wi_stale') = 3,
              'a estatística persistente continua dizendo 3 linhas');

SELECT '== 3. igualdade com constante: a estimativa sai certa mesmo com a estatística velha ==' AS '';
EXPLAIN SELECT * FROM wi_stale WHERE status = 'pending';
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM wi_stale WHERE status = 'pending';
CALL wi_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'ref'
              AND JSON_VALUE(@plan, '$.query_block.table.rows_examined_per_scan') = 33,
              'status = ''pending'': índice usado, 33 linhas estimadas (o real): o otimizador contou no índice');
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM wi_stale WHERE f1 > 0;
CALL wi_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'ALL'
              AND JSON_VALUE(@plan, '$.query_block.table.rows_examined_per_scan') > 2000000,
              'f1 > 0: full scan estimado em milhões de linhas; a contagem de linhas em memória não ficou em 3');

SELECT '== 4. onde a estatística velha aparece: join (o valor de f1 vem de outra tabela) ==' AS '';
EXPLAIN ANALYZE SELECT * FROM wi_stale_keys k JOIN wi_stale s ON s.f1 = k.k;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM wi_stale_keys k JOIN wi_stale s ON s.f1 = k.k;
SET @stale_estimate = JSON_VALUE(@plan, '$.query_block.nested_loop[1].table.rows_examined_per_scan');
CALL wi_check(@stale_estimate = 1,
              'estatística velha: o plano estima 1 linha de wi_stale por chave; o real são 30');

SELECT '== 5. o remédio: ANALYZE TABLE depois da carga ==' AS '';
ANALYZE TABLE wi_stale;
SELECT n_rows FROM mysql.innodb_table_stats WHERE database_name = 'lab' AND table_name = 'wi_stale';
SELECT index_name, stat_value AS distinct_values
FROM mysql.innodb_index_stats
WHERE database_name = 'lab' AND table_name = 'wi_stale' AND stat_name = 'n_diff_pfx01';
EXPLAIN ANALYZE SELECT * FROM wi_stale_keys k JOIN wi_stale s ON s.f1 = k.k;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM wi_stale_keys k JOIN wi_stale s ON s.f1 = k.k;
SET @fresh_estimate = JSON_VALUE(@plan, '$.query_block.nested_loop[1].table.rows_examined_per_scan');
SELECT @stale_estimate AS linhas_por_chave_antes, @fresh_estimate AS linhas_por_chave_depois, 30 AS linhas_por_chave_real;
CALL wi_check(@fresh_estimate BETWEEN 20 AND 45,
              'estatística atualizada: a estimativa por chave passa a ficar perto de 30');
