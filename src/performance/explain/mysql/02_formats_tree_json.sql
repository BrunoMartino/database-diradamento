-- EXPLAIN · MySQL · 02: FORMAT=TREE e FORMAT=JSON
--
-- FORMAT=TREE mostra o plano como árvore de operações, com custo e linhas
-- estimadas por nó. Lê-se como no PostgreSQL: do nó mais indentado (o que
-- roda primeiro) para fora. FORMAT=JSON traz o mesmo plano com mais
-- detalhe: custo separado em leitura e avaliação, e used_columns, as
-- colunas que a query de fato lê.
--
-- O custo, como no PostgreSQL, é unidade arbitrária, não tempo. E só tem
-- um número: não existe o startup cost.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain/mysql/02_formats_tree_json.sql

EXPLAIN FORMAT=TREE SELECT * FROM grades;
EXPLAIN FORMAT=TREE SELECT * FROM grades WHERE g = 50;
EXPLAIN FORMAT=TREE SELECT * FROM grades WHERE name = 'd1524adbbd8eed2bf4';

-- O custo da tabela inteira, lido do JSON.
EXPLAIN FORMAT=JSON INTO @full SELECT * FROM grades;
SELECT JSON_VALUE(@full, '$.query_block.cost_info.query_cost') AS full_scan_cost,
       JSON_VALUE(@full, '$.query_block.table.rows_examined_per_scan') AS estimated_rows;

-- JSON: cost_info e used_columns.
EXPLAIN FORMAT=JSON SELECT g FROM grades WHERE g = 50;

EXPLAIN FORMAT=JSON INTO @one SELECT g FROM grades WHERE g = 50;
EXPLAIN FORMAT=JSON INTO @all SELECT * FROM grades WHERE g = 50;
SELECT JSON_EXTRACT(@one, '$.query_block.table.used_columns')  AS used_columns_select_g,
       JSON_VALUE(@one, '$.query_block.cost_info.query_cost')  AS cost_select_g,
       JSON_EXTRACT(@all, '$.query_block.table.used_columns')  AS used_columns_select_star,
       JSON_VALUE(@all, '$.query_block.cost_info.query_cost')  AS cost_select_star;

SELECT perf_check(JSON_LENGTH(@one, '$.query_block.table.used_columns') = 1
                  AND JSON_LENGTH(@all, '$.query_block.table.used_columns') = 3,
                  'used_columns: 1 coluna pedindo g, 3 pedindo *') AS checked;
SELECT perf_check(CAST(JSON_VALUE(@one, '$.query_block.cost_info.query_cost') AS DECIMAL(20, 2))
                  < CAST(JSON_VALUE(@all, '$.query_block.cost_info.query_cost') AS DECIMAL(20, 2)),
                  'pedir só g custa menos: o índice responde sem ir à tabela') AS checked;
