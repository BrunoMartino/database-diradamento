-- Índices compostos · MySQL · 06: manter (customer_id) e (customer_id, status, created_at) ao mesmo tempo
--
-- O composto já atende tudo que o índice só em customer_id atende, porque
-- customer_id é o prefixo dele. Este arquivo mede o que se paga por manter
-- os dois: espaço, e trabalho de índice a mais em todo insert.
--
-- Remover um índice existente que ficou redundante NÃO é o padrão: é uma das
-- decisões que se leva ao desenvolvedor (ver "Regra de conduta" no README).
--
-- O redo gerado é um contador global do servidor: só vale com o servidor
-- sem outra carga. As conferências usam tamanho e plano.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/indexing/composite_indexes/mysql/06_redundant_prefix_index.sql

source src/indexing/composite_indexes/mysql/_helpers.sql

DROP PROCEDURE IF EXISTS ci_dup_build;
DROP PROCEDURE IF EXISTS ci_dup_insert;
DELIMITER //
-- Cópia de 500.000 pedidos, para os inserts do teste não mexerem em ci_orders.
CREATE PROCEDURE ci_dup_build()
BEGIN
    DROP TABLE IF EXISTS ci_dup;
    CREATE TABLE ci_dup LIKE ci_orders;
    CALL ci_drop_indexes('ci_dup');
    INSERT INTO ci_dup SELECT * FROM ci_orders WHERE id <= 500000;
END//
-- Insere mais 100.000 pedidos; deixa o tempo em @ci_ms e o redo gerado em @ci_redo_mb.
CREATE PROCEDURE ci_dup_insert()
BEGIN
    DECLARE started DATETIME(6);
    DECLARE lsn BIGINT;
    SELECT variable_value INTO lsn FROM performance_schema.global_status
    WHERE variable_name = 'Innodb_redo_log_current_lsn';
    SET started = SYSDATE(6);
    INSERT INTO ci_dup SELECT * FROM ci_orders WHERE id > 500000 AND id <= 600000;
    SET @ci_ms = ROUND(TIMESTAMPDIFF(MICROSECOND, started, SYSDATE(6)) / 1000);
    SELECT ROUND((variable_value - lsn) / 1024 / 1024, 1) INTO @ci_redo_mb FROM performance_schema.global_status
    WHERE variable_name = 'Innodb_redo_log_current_lsn';
END//
DELIMITER ;

SELECT '== 1. insert de 100.000 pedidos: sem índice secundário, só com o composto, com os dois ==' AS '';
CALL ci_dup_build();
CALL ci_dup_insert();
SET @ms_none = @ci_ms, @redo_none = @ci_redo_mb;

CALL ci_dup_build();
ALTER TABLE ci_dup ADD INDEX ci_dup_customer_status_created_idx (customer_id, status, created_at);
CALL ci_dup_insert();
SET @ms_composite = @ci_ms, @redo_composite = @ci_redo_mb;

CALL ci_dup_build();
ALTER TABLE ci_dup ADD INDEX ci_dup_customer_status_created_idx (customer_id, status, created_at),
                   ADD INDEX ci_dup_customer_idx (customer_id);
CALL ci_dup_insert();
SET @ms_both = @ci_ms, @redo_both = @ci_redo_mb;
ANALYZE TABLE ci_dup;

SELECT 'sem índice secundário' AS cenario, @redo_none AS redo_mb, CAST(@ms_none AS SIGNED) AS insert_ms
UNION ALL SELECT 'só o composto', @redo_composite, CAST(@ms_composite AS SIGNED)
UNION ALL SELECT 'composto + (customer_id)', @redo_both, CAST(@ms_both AS SIGNED);
SELECT '(redo e tempo: uma execução, com o servidor sem outra carga; variam com a máquina)' AS '';

SELECT '== 2. espaço ==' AS '';
SELECT index_name, ROUND(stat_value * @@innodb_page_size / 1024 / 1024, 1) AS size_mb
FROM mysql.innodb_index_stats
WHERE database_name = 'lab' AND table_name = 'ci_dup' AND stat_name = 'size' AND index_name <> 'PRIMARY'
ORDER BY index_name;
CALL ci_check((SELECT COUNT(*) FROM mysql.innodb_index_stats
               WHERE database_name = 'lab' AND table_name = 'ci_dup' AND stat_name = 'size'
                 AND index_name = 'ci_dup_customer_idx' AND stat_value * @@innodb_page_size > 5 * 1024 * 1024) = 1,
              'o índice só em customer_id ocupa mais de 5 MB que o composto já cobre');

SELECT '== 3. a consulta só por cliente, com os dois índices e só com o composto ==' AS '';
EXPLAIN SELECT * FROM ci_dup WHERE customer_id = 42;
CALL ci_reads('SELECT COUNT(total) INTO @ci_sink FROM ci_dup WHERE customer_id = 42');
SET @reads_both = @ci_reads;
ALTER TABLE ci_dup DROP INDEX ci_dup_customer_idx;
EXPLAIN SELECT * FROM ci_dup WHERE customer_id = 42;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM ci_dup WHERE customer_id = 42;
CALL ci_check(JSON_VALUE(@plan, '$.query_block.table.key') = 'ci_dup_customer_status_created_idx'
              AND JSON_VALUE(@plan, '$.query_block.table.access_type') = 'ref',
              'sem o simples, a mesma consulta é atendida pelo prefixo do composto (ref)');
CALL ci_reads('SELECT COUNT(total) INTO @ci_sink FROM ci_dup WHERE customer_id = 42');
SELECT @reads_both AS `entradas lidas com os dois índices`, @ci_reads AS `entradas lidas só com o composto`;
CALL ci_check(@reads_both = @ci_reads, 'e lê exatamente as mesmas entradas');
