-- Indexação no MySQL · MySQL · 01: no InnoDB a tabela é o índice da PK
--
-- O InnoDB não tem um heap separado: as linhas moram nas folhas do índice da
-- primary key (índice clustered). O que o próprio MySQL mostra:
--   - a PK aparece como índice do tipo 3 (clustered) e tem todas as colunas;
--   - o "tamanho dos dados" da tabela é exatamente o tamanho do índice PRIMARY;
--   - ler em ordem de PK não precisa ordenar: as linhas já estão nessa ordem.
--
-- Só lê catálogo e planos. Pressupõe 00_setup.sql (myidx_users, 1 milhão de
-- linhas). Uma sessão só.
--
-- Rodar: tools/run src/indexing/mysql_indexing/mysql/01_table_is_the_primary_key.sql

-- @A [linhas 3]  TYPE 3 = clustered; TYPE 0 = secundário comum
SELECT i.NAME, i.TYPE, i.N_FIELDS
FROM information_schema.INNODB_INDEXES AS i
JOIN information_schema.INNODB_TABLES AS t USING (TABLE_ID)
WHERE t.NAME = CONCAT(DATABASE(), '/myidx_users')
ORDER BY i.INDEX_ID;

-- @A [valor 3]  o índice PRIMARY é o clustered
SELECT i.TYPE, i.N_FIELDS
FROM information_schema.INNODB_INDEXES AS i
JOIN information_schema.INNODB_TABLES AS t USING (TABLE_ID)
WHERE t.NAME = CONCAT(DATABASE(), '/myidx_users') AND i.NAME = 'PRIMARY';

-- @A [valor 5]  ele guarda as 5 colunas da tabela (mais 2 campos internos do InnoDB: N_FIELDS = 7)
SELECT COUNT(*) AS table_columns FROM information_schema.COLUMNS
WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'myidx_users';

-- information_schema.TABLES guarda os tamanhos em cache por um dia; zerar o
-- prazo faz a consulta ler o valor atual.
-- @A [valor 1]  DATA_LENGTH (os "dados" da tabela) = páginas do índice PRIMARY x tamanho da página
SET SESSION information_schema_stats_expiry = 0;
SELECT t.DATA_LENGTH = s.stat_value * @@innodb_page_size AS data_is_the_primary_index,
       t.DATA_LENGTH, s.stat_value AS primary_pages, @@innodb_page_size AS page_size
FROM information_schema.TABLES AS t
JOIN mysql.innodb_index_stats AS s ON s.database_name = t.TABLE_SCHEMA AND s.table_name = t.TABLE_NAME
WHERE t.TABLE_SCHEMA = DATABASE() AND t.TABLE_NAME = 'myidx_users'
  AND s.index_name = 'PRIMARY' AND s.stat_name = 'size';

-- @A [valor 1]  INDEX_LENGTH conta só os secundários
SELECT t.INDEX_LENGTH = SUM(s.stat_value) * @@innodb_page_size AS index_length_is_secondaries_only,
       t.INDEX_LENGTH, SUM(s.stat_value) AS secondary_pages
FROM information_schema.TABLES AS t
JOIN mysql.innodb_index_stats AS s ON s.database_name = t.TABLE_SCHEMA AND s.table_name = t.TABLE_NAME
WHERE t.TABLE_SCHEMA = DATABASE() AND t.TABLE_NAME = 'myidx_users'
  AND s.index_name <> 'PRIMARY' AND s.stat_name = 'size'
GROUP BY t.INDEX_LENGTH;

-- @A [linhas 1]  busca pela PK: type const, key PRIMARY; a linha inteira está na folha do índice
EXPLAIN SELECT * FROM myidx_users WHERE id = 500000;

-- @A [valor false]  ORDER BY id não ordena nada: percorre o índice PRIMARY, que já é a tabela
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM myidx_users ORDER BY id LIMIT 5;
SELECT JSON_EXTRACT(@plan, '$.query_block.ordering_operation.using_filesort') AS using_filesort,
       JSON_UNQUOTE(JSON_EXTRACT(@plan, '$.query_block.ordering_operation.table.key')) AS index_used;

-- @A [valor true]  ORDER BY por uma coluna sem índice precisa ordenar (filesort)
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM myidx_users ORDER BY name LIMIT 5;
SELECT JSON_EXTRACT(@plan, '$.query_block.ordering_operation.using_filesort') AS using_filesort,
       JSON_UNQUOTE(JSON_EXTRACT(@plan, '$.query_block.ordering_operation.table.access_type')) AS access_type;
