-- EXPLAIN · MySQL · 06: ORDER BY com e sem índice (Experimento 1)
--
-- g tem índice, name não. A diferença para o PostgreSQL está no ORDER BY g
-- sem LIMIT: pedindo todas as colunas das 10 milhões de linhas, o MySQL NÃO
-- usa o índice de g. Ele lê a tabela inteira e ordena (Using filesort),
-- porque percorrer o índice secundário obrigaria a uma descida na tabela
-- por linha. O índice entra quando a query pede poucas linhas (LIMIT) ou
-- só colunas que ele já tem (Using index).
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain/mysql/06_order_by_index.sql

-- ORDER BY name: sem índice, só resta ler tudo e ordenar.
EXPLAIN SELECT * FROM grades ORDER BY name;
EXPLAIN FORMAT=TREE SELECT * FROM grades ORDER BY name;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM grades ORDER BY name;
SELECT perf_check(JSON_VALUE(@plan, '$.query_block.ordering_operation.using_filesort') = 'true'
                  AND JSON_VALUE(@plan, '$.query_block.ordering_operation.table.access_type') = 'ALL',
                  'ORDER BY name: type ALL com Using filesort') AS checked;

-- ORDER BY g, todas as colunas, sem LIMIT: também filesort, apesar do índice.
EXPLAIN SELECT * FROM grades ORDER BY g;
EXPLAIN FORMAT=TREE SELECT * FROM grades ORDER BY g;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM grades ORDER BY g;
SELECT perf_check(JSON_VALUE(@plan, '$.query_block.ordering_operation.using_filesort') = 'true'
                  AND JSON_VALUE(@plan, '$.query_block.ordering_operation.table.access_type') = 'ALL',
                  'ORDER BY g sem LIMIT: type ALL com Using filesort, o índice de g fica de fora') AS checked;

-- Com LIMIT 10 o índice entrega as 10 primeiras e para: rows = 10.
EXPLAIN SELECT * FROM grades ORDER BY g LIMIT 10;
EXPLAIN FORMAT=TREE SELECT * FROM grades ORDER BY g LIMIT 10;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM grades ORDER BY g LIMIT 10;
SELECT perf_check(JSON_VALUE(@plan, '$.query_block.ordering_operation.using_filesort') = 'false'
                  AND JSON_VALUE(@plan, '$.query_block.ordering_operation.table.key') = 'grades_g_idx'
                  AND JSON_VALUE(@plan, '$.query_block.ordering_operation.table.rows_examined_per_scan') = 10,
                  'ORDER BY g LIMIT 10: índice de g, sem filesort, 10 linhas lidas') AS checked;

-- Pedindo só g, o índice tem tudo: type index com Using index, sem filesort.
EXPLAIN SELECT g FROM grades ORDER BY g;
EXPLAIN FORMAT=JSON INTO @plan SELECT g FROM grades ORDER BY g;
SELECT perf_check(JSON_VALUE(@plan, '$.query_block.ordering_operation.using_filesort') = 'false'
                  AND JSON_VALUE(@plan, '$.query_block.ordering_operation.table.using_index') = 'true',
                  'SELECT g ... ORDER BY g: Using index, sem filesort') AS checked;

-- Sem índice, o LIMIT não evita a leitura da tabela inteira.
EXPLAIN SELECT * FROM grades ORDER BY name LIMIT 10;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM grades ORDER BY name LIMIT 10;
SELECT perf_check(JSON_VALUE(@plan, '$.query_block.ordering_operation.using_filesort') = 'true'
                  AND JSON_VALUE(@plan, '$.query_block.ordering_operation.table.rows_examined_per_scan') > 9000000,
                  'ORDER BY name LIMIT 10: ainda lê a tabela inteira e ordena') AS checked;
