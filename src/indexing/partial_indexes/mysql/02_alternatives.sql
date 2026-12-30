-- Índices parciais · MySQL · 02: o que existe no lugar, e o que cada alternativa entrega
--
-- Sem índice parcial, sobram cinco caminhos para "poucas linhas quentes
-- numa tabela grande". Cada um é criado em pi_orders e medido em
-- páginas-folha de 16 kB (onde ficam as entradas do índice) e em plano:
--   1. índice comum em (status);
--   2. coluna gerada que vale NULL fora da condição, com índice;
--   3. índice funcional com a mesma expressão (sem coluna visível);
--   4. índice composto comum em (customer_id, status);
--   5. tabela separada só com as linhas quentes.
-- Prova que 2 e 3 ficam menores, mas continuam com uma entrada por linha
-- (o InnoDB indexa NULL), e que só são usados quando a consulta escreve a
-- coluna gerada ou a expressão exata.
--
-- Pressupõe: 00_setup.sql
-- Rodar: tools/run src/indexing/partial_indexes/mysql/02_alternatives.sql

source src/indexing/partial_indexes/mysql/_helpers.sql

-- Volta pi_orders ao estado do 00_setup, caso uma execução anterior tenha parado no meio.
CALL pi_drop_index('pi_orders', 'pi_orders_status_full');
CALL pi_drop_index('pi_orders', 'pi_orders_active_flag');
CALL pi_drop_index('pi_orders', 'pi_orders_active_customer_fn');
CALL pi_drop_index('pi_orders', 'pi_orders_customer_status');
CALL pi_drop_column('pi_orders', 'active_flag');
DROP TABLE IF EXISTS pi_orders_hot;

SELECT '== 1. Índice comum em (status): 1.000.000 de entradas ==' AS '';
CREATE INDEX pi_orders_status_full ON pi_orders (status);

EXPLAIN SELECT * FROM pi_orders WHERE status = 'active';
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM pi_orders WHERE status = 'active';
CALL pi_check(pi_plan_type(@plan) = 'ref' AND pi_plan_key(@plan) = 'pi_orders_status_full',
              'ativos (1%): busca pelo índice (type = ref)');

SELECT '-- os concluídos (99%): o otimizador também vai pelo índice' AS '';
EXPLAIN SELECT * FROM pi_orders WHERE status = 'completed';
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM pi_orders WHERE status = 'completed';
CALL pi_check(pi_plan_type(@plan) = 'ref' AND pi_plan_key(@plan) = 'pi_orders_status_full',
              'concluídos (99%): o plano escolhido é o índice, não a varredura da tabela');

SELECT '-- a mesma consulta, executada pelo índice e pela varredura (o tempo varia com a máquina)' AS '';
EXPLAIN ANALYZE SELECT * FROM pi_orders WHERE status = 'completed';
EXPLAIN ANALYZE SELECT * FROM pi_orders IGNORE INDEX (pi_orders_status_full) WHERE status = 'completed';

SELECT '== 2. Coluna gerada que vale NULL fora da condição, com índice ==' AS '';
ALTER TABLE pi_orders
    ADD COLUMN active_flag TINYINT AS (IF(status = 'active', 1, NULL)) VIRTUAL,
    ADD INDEX pi_orders_active_flag (active_flag);
ANALYZE TABLE pi_orders;

SELECT index_name, stat_value AS leaf_pages, stat_value * @@innodb_page_size DIV 1024 AS leaf_kb
FROM mysql.innodb_index_stats
WHERE database_name = DATABASE() AND table_name = 'pi_orders' AND stat_name = 'n_leaf_pages'
  AND index_name IN ('pi_orders_status_full', 'pi_orders_active_flag')
ORDER BY stat_value DESC;
CALL pi_check(pi_leaf_pages('pi_orders', 'pi_orders_active_flag') < pi_leaf_pages('pi_orders', 'pi_orders_status_full'),
              'o índice da coluna gerada é menor que o índice em (status)');
CALL pi_check(pi_leaf_pages('pi_orders', 'pi_orders_active_flag') * 4 > pi_leaf_pages('pi_orders', 'pi_orders_status_full'),
              'mas não chega a ser 4 vezes menor: continua com uma entrada por linha');

SELECT '-- prova de que as linhas fora da condição estão no índice, com chave NULL' AS '';
EXPLAIN SELECT COUNT(*) FROM pi_orders WHERE active_flag IS NULL;
EXPLAIN FORMAT=JSON INTO @plan SELECT COUNT(*) FROM pi_orders WHERE active_flag IS NULL;
CALL pi_check(pi_plan_key(@plan) = 'pi_orders_active_flag'
              AND JSON_EXTRACT(@plan, '$.query_block.table.using_index') = TRUE,
              'a contagem dos NULL é respondida só pelo índice (Using index)');
CALL pi_check((SELECT COUNT(*) FROM pi_orders FORCE INDEX (pi_orders_active_flag) WHERE active_flag IS NULL) = 990000,
              'o índice guarda 990.000 entradas NULL, uma para cada pedido concluído');

SELECT '-- só é usado por quem consulta a coluna gerada' AS '';
DROP INDEX pi_orders_status_full ON pi_orders;
EXPLAIN SELECT * FROM pi_orders WHERE active_flag = 1;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM pi_orders WHERE active_flag = 1;
CALL pi_check(pi_plan_type(@plan) = 'ref' AND pi_plan_key(@plan) = 'pi_orders_active_flag',
              'WHERE active_flag = 1: usa o índice');
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM pi_orders WHERE status = 'active';
CALL pi_check(pi_plan_type(@plan) = 'ALL',
              'WHERE status = ''active'': o otimizador não deduz a coluna gerada, varre a tabela (type = ALL)');

SELECT '== 3. Índice funcional: a mesma ideia sem coluna visível ==' AS '';
CREATE INDEX pi_orders_active_customer_fn ON pi_orders ((IF(status = 'active', customer_id, NULL)));
EXPLAIN SELECT * FROM pi_orders WHERE IF(status = 'active', customer_id, NULL) = 4242;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM pi_orders WHERE IF(status = 'active', customer_id, NULL) = 4242;
CALL pi_check(pi_plan_type(@plan) = 'ref' AND pi_plan_key(@plan) = 'pi_orders_active_customer_fn',
              'a consulta repete a expressão do índice: usa');
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM pi_orders WHERE customer_id = 4242 AND status = 'active';
CALL pi_check(pi_plan_type(@plan) = 'ALL',
              'customer_id = 4242 AND status = ''active'' (a consulta natural): não usa, varre a tabela');
EXPLAIN FORMAT=JSON INTO @plan
SELECT * FROM pi_orders WHERE CASE WHEN status = 'active' THEN customer_id END = 4242;
CALL pi_check(pi_plan_type(@plan) = 'ALL',
              'CASE WHEN equivalente: expressão escrita de outro jeito, não usa');

SELECT '-- o índice funcional ainda está sendo usado? o contador por índice responde' AS '';
SELECT count_fetch INTO @fetched_before FROM performance_schema.table_io_waits_summary_by_index_usage
WHERE object_schema = DATABASE() AND object_name = 'pi_orders' AND index_name = 'pi_orders_active_customer_fn';
SELECT COUNT(*) INTO @ignored FROM pi_orders WHERE IF(status = 'active', customer_id, NULL) = 4242;
SELECT COUNT(*) INTO @ignored FROM pi_orders WHERE IF(status = 'active', customer_id, NULL) = 4243;
SELECT COUNT(*) INTO @ignored FROM pi_orders WHERE customer_id = 4242 AND status = 'active';
SELECT count_fetch INTO @fetched_after FROM performance_schema.table_io_waits_summary_by_index_usage
WHERE object_schema = DATABASE() AND object_name = 'pi_orders' AND index_name = 'pi_orders_active_customer_fn';
CALL pi_check(@fetched_after - @fetched_before = 2,
              'três consultas, duas com a expressão: count_fetch subiu 2 (linhas lidas pelo índice); a natural não conta');

SELECT '== 4. Índice composto comum em (customer_id, status) ==' AS '';
CREATE INDEX pi_orders_customer_status ON pi_orders (customer_id, status);
EXPLAIN SELECT * FROM pi_orders WHERE customer_id = 4242 AND status = 'active';
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM pi_orders WHERE customer_id = 4242 AND status = 'active';
CALL pi_check(pi_plan_type(@plan) = 'ref' AND pi_plan_key(@plan) = 'pi_orders_customer_status',
              'a consulta natural usa o composto, sem reescrita');

SELECT '== 5. Tabela separada só com as linhas quentes ==' AS '';
CREATE TABLE pi_orders_hot (
    id          INT PRIMARY KEY,
    customer_id INT NOT NULL,
    KEY pi_orders_hot_customer (customer_id)
) ENGINE = InnoDB
SELECT id, customer_id FROM pi_orders WHERE status = 'active';
EXPLAIN SELECT o.* FROM pi_orders_hot h JOIN pi_orders o ON o.id = h.id WHERE h.customer_id = 4242;
CALL pi_check((SELECT COUNT(*) FROM pi_orders_hot h JOIN pi_orders o ON o.id = h.id WHERE h.customer_id = 4242)
              = (SELECT COUNT(*) FROM pi_orders WHERE customer_id = 4242 AND status = 'active'),
              'a tabela quente devolve os mesmos pedidos ativos do cliente');

SELECT '== Tamanho de cada alternativa (páginas-folha de 16 kB) ==' AS '';
ANALYZE TABLE pi_orders, pi_orders_hot;
SELECT table_name, index_name, stat_value AS leaf_pages, stat_value * @@innodb_page_size DIV 1024 AS leaf_kb
FROM mysql.innodb_index_stats
WHERE database_name = DATABASE() AND table_name IN ('pi_orders', 'pi_orders_hot') AND stat_name = 'n_leaf_pages'
ORDER BY table_name, stat_value DESC;
CALL pi_check(pi_leaf_pages('pi_orders_hot', 'pi_orders_hot_customer') * 50
              < pi_leaf_pages('pi_orders', 'pi_orders_active_customer_fn'),
              'só a tabela separada chega a um índice mais de 50 vezes menor');

CALL pi_drop_index('pi_orders', 'pi_orders_active_flag');
CALL pi_drop_index('pi_orders', 'pi_orders_active_customer_fn');
CALL pi_drop_index('pi_orders', 'pi_orders_customer_status');
CALL pi_drop_column('pi_orders', 'active_flag');
DROP TABLE pi_orders_hot;
