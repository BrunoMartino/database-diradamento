-- B-tree vs. B+ tree · MySQL · 04: chave mais larga, árvore maior
--
-- O mesmo milhão de linhas com três índices secundários: chave BIGINT (8
-- bytes), CHAR(36) e VARCHAR(192). Página de 16 kB dividida por entrada
-- maior dá menos entradas por página e mais páginas. Pressupõe 00_setup.sql.
--
-- Rodar: tools/run src/indexing/b_tree_vs_b_plus_tree/mysql/04_key_width.sql

-- @A [linhas 3]  folhas e tamanho de cada índice secundário
SELECT index_name,
       MAX(CASE WHEN stat_name = 'n_leaf_pages' THEN stat_value END) AS leaf_pages,
       ROUND(1000000 / MAX(CASE WHEN stat_name = 'n_leaf_pages' THEN stat_value END)) AS entries_per_leaf,
       CONCAT(ROUND(MAX(CASE WHEN stat_name = 'size' THEN stat_value END) * @@innodb_page_size / 1024 / 1024), ' MB') AS size
FROM mysql.innodb_index_stats
WHERE database_name = 'lab' AND table_name = 'bpt_keys' AND index_name <> 'PRIMARY'
  AND stat_name IN ('n_leaf_pages', 'size')
GROUP BY index_name
ORDER BY leaf_pages;

-- @A [valor > 2]  CHAR(36): mais de 2 vezes as folhas do índice BIGINT
SELECT ROUND(u.stat_value / b.stat_value, 1) AS times_more_leaves
FROM mysql.innodb_index_stats u, mysql.innodb_index_stats b
WHERE u.database_name = 'lab' AND u.table_name = 'bpt_keys' AND u.index_name = 'bpt_keys_uuid' AND u.stat_name = 'n_leaf_pages'
  AND b.database_name = 'lab' AND b.table_name = 'bpt_keys' AND b.index_name = 'bpt_keys_bigint' AND b.stat_name = 'n_leaf_pages';

-- @A [valor > 9]  VARCHAR(192): mais de 9 vezes
SELECT ROUND(l.stat_value / b.stat_value, 1) AS times_more_leaves
FROM mysql.innodb_index_stats l, mysql.innodb_index_stats b
WHERE l.database_name = 'lab' AND l.table_name = 'bpt_keys' AND l.index_name = 'bpt_keys_long' AND l.stat_name = 'n_leaf_pages'
  AND b.database_name = 'lab' AND b.table_name = 'bpt_keys' AND b.index_name = 'bpt_keys_bigint' AND b.stat_name = 'n_leaf_pages';

-- @A [valor 10000]  10.000 buscas espalhadas por k_long trazem para a memória as páginas internas desse índice
SET SESSION cte_max_recursion_depth = 100000;
WITH RECURSIVE s (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM s WHERE n < 10000)
SELECT COUNT(t.k_long) FROM s JOIN bpt_keys t FORCE INDEX (bpt_keys_long) ON t.k_long = REPEAT(MD5(s.n * 100), 6);

-- @A [valor 10000]  e por k_bigint
WITH RECURSIVE s (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM s WHERE n < 10000)
SELECT COUNT(t.k_bigint) FROM s JOIN bpt_keys t FORCE INDEX (bpt_keys_bigint) ON t.k_bigint = s.n * 100;

-- @A [linhas 2]  a raiz de cada índice: quantos registros (filhas) e quantos bytes por registro de página interna
SELECT index_name, records AS root_records, bytes_per_record
FROM bpt_pages
WHERE table_name = 'bpt_keys' AND index_name IN ('bpt_keys_bigint', 'bpt_keys_long') AND is_root
ORDER BY index_name;

-- @A [valor 1]  BIGINT: abaixo da raiz, uma página interna por registro da raiz. Um nível interno, 3 níveis ao todo
SELECT COUNT(*) = MAX(r.records) AS single_internal_level, COUNT(*) AS internal_pages_below_root, MAX(r.records) AS root_records
FROM bpt_pages p
JOIN bpt_pages r ON r.table_name = p.table_name AND r.index_name = p.index_name AND r.is_root
WHERE p.table_name = 'bpt_keys' AND p.index_name = 'bpt_keys_bigint' AND NOT p.is_root
  AND p.bytes_per_record = r.bytes_per_record;

-- @A [valor 1]  VARCHAR(192): há muito mais páginas internas do que registros na raiz. Existe um segundo nível interno, 4 níveis ao todo
SELECT COUNT(*) > MAX(r.records) AS more_than_one_internal_level, COUNT(*) AS internal_pages_below_root, MAX(r.records) AS root_records
FROM bpt_pages p
JOIN bpt_pages r ON r.table_name = p.table_name AND r.index_name = p.index_name AND r.is_root
WHERE p.table_name = 'bpt_keys' AND p.index_name = 'bpt_keys_long' AND NOT p.is_root
  AND p.bytes_per_record = r.bytes_per_record;
