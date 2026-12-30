-- EXPLAIN · MySQL · 01: as colunas do EXPLAIN
--
-- No MySQL o EXPLAIN padrão devolve uma tabela, uma linha por tabela lida.
-- As colunas que importam:
--   type      como a tabela é acessada: ALL (inteira), index (índice inteiro),
--             range (faixa do índice), ref (igualdade em índice não único),
--             const (uma linha pela chave primária ou índice único)
--   key       o índice escolhido (possible_keys são os candidatos)
--   rows      estimativa de linhas LIDAS, não devolvidas
--   filtered  estimativa do percentual das lidas que passa pelo WHERE
--   Extra     Using where, Using index, Using filesort, entre outros
-- Não há startup cost nem width: custo só aparece em FORMAT=TREE e
-- FORMAT=JSON (exemplo 02).
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain/mysql/01_explain_columns.sql

-- Sem filtro: type ALL, a tabela inteira.
EXPLAIN SELECT * FROM grades;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM grades;
SELECT perf_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'ALL',
                  'sem filtro: type ALL') AS checked;

-- Pela chave primária: type const, uma linha.
EXPLAIN SELECT * FROM grades WHERE id = 10;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM grades WHERE id = 10;
SELECT perf_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'const'
                  AND JSON_VALUE(@plan, '$.query_block.table.key') = 'PRIMARY',
                  'id = 10: type const pela PRIMARY') AS checked;

-- Igualdade no índice secundário de g: type ref.
EXPLAIN SELECT * FROM grades WHERE g = 50;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM grades WHERE g = 50;
SELECT perf_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'ref'
                  AND JSON_VALUE(@plan, '$.query_block.table.key') = 'grades_g_idx',
                  'g = 50: type ref pelo índice de g') AS checked;

-- Faixa estreita no índice de g: type range.
EXPLAIN SELECT * FROM grades WHERE g < 1;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM grades WHERE g < 1;
SELECT perf_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'range',
                  'g < 1: type range') AS checked;

-- Filtro em coluna sem índice: type ALL com "Using where". O servidor lê
-- todas as linhas (rows) e estima que 10% passam pelo filtro (filtered).
EXPLAIN SELECT * FROM grades WHERE name = 'd1524adbbd8eed2bf4';
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM grades WHERE name = 'd1524adbbd8eed2bf4';
SELECT perf_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'ALL'
                  AND JSON_VALUE(@plan, '$.query_block.table.filtered') = '10.00'
                  AND JSON_VALUE(@plan, '$.query_block.table.attached_condition') IS NOT NULL,
                  'filtro por name: type ALL, filtered 10.00, com condição (Using where)') AS checked;

-- Tudo o que a query pede está no índice: "Using index". A tabela nem é
-- lida. É o equivalente do Index Only Scan do PostgreSQL.
EXPLAIN SELECT g FROM grades WHERE g = 50;
EXPLAIN FORMAT=JSON INTO @plan SELECT g FROM grades WHERE g = 50;
SELECT perf_check(JSON_VALUE(@plan, '$.query_block.table.using_index') = 'true',
                  'SELECT g ... WHERE g = 50: Using index') AS checked;

-- Ordenar por coluna sem índice: "Using filesort", a ordenação é feita à
-- parte, depois de ler tudo.
EXPLAIN SELECT * FROM grades ORDER BY name;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM grades ORDER BY name;
SELECT perf_check(JSON_VALUE(@plan, '$.query_block.ordering_operation.using_filesort') = 'true',
                  'ORDER BY name: Using filesort') AS checked;
