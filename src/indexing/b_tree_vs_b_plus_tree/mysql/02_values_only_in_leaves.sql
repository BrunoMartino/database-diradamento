-- B-tree vs. B+ tree · MySQL · 02: o valor só mora na folha
--
-- No índice clustered o "valor" é a linha inteira, e ela só existe nas
-- folhas: registro de folha tem 55 bytes, registro de página interna tem
-- 17 (chave e número da página filha). No índice secundário o valor é a PK.
-- Pressupõe 00_setup.sql.
--
-- Rodar: tools/run src/indexing/b_tree_vs_b_plus_tree/mysql/02_values_only_in_leaves.sql

-- @A [valor BTREE]  o MySQL chama os dois índices de BTREE
SELECT INDEX_TYPE, INDEX_NAME, COLUMN_NAME
FROM information_schema.STATISTICS
WHERE TABLE_SCHEMA = 'lab' AND TABLE_NAME = 'bpt_1m'
ORDER BY INDEX_NAME;

-- @A [valor 1000]  traz para a memória a raiz e as páginas internas dos dois índices
SET SESSION cte_max_recursion_depth = 10000;
WITH RECURSIVE s (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM s WHERE n < 1000)
SELECT COUNT(t.pad) FROM s JOIN bpt_1m t ON t.id = s.n * 1000;

-- @A [valor 1000]
WITH RECURSIVE s (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM s WHERE n < 1000)
SELECT COUNT(t.k) FROM s JOIN bpt_1m t FORCE INDEX (bpt_1m_k) ON t.k = s.n * 1000;

-- @A [linhas 4]  páginas em memória por índice e por tamanho de registro; a linha com has_root = 1 é o grupo das páginas internas
SELECT index_name, bytes_per_record, COUNT(*) AS pages_in_memory,
       MAX(records) AS max_records_per_page, MAX(is_root) AS has_root
FROM bpt_pages
WHERE table_name = 'bpt_1m'
GROUP BY index_name, bytes_per_record
ORDER BY index_name, has_root DESC;

-- @A [valor 17]  PK, página interna: 8 bytes de chave, 4 do número da página filha, 5 de cabeçalho. Sem linha
SELECT bytes_per_record, records FROM bpt_pages
WHERE table_name = 'bpt_1m' AND index_name = 'PRIMARY' AND is_root;

-- @A [valor 55]  PK, todas as outras páginas (as folhas): a linha inteira (id, k, pad e os campos internos de transação), até 274 linhas por página
SELECT bytes_per_record, MAX(records) AS max_rows_per_leaf, COUNT(*) AS pages_in_memory
FROM bpt_pages
WHERE table_name = 'bpt_1m' AND index_name = 'PRIMARY' AND bytes_per_record <> 17
GROUP BY bytes_per_record;

-- @A [valor k + id]  índice secundário em k: o InnoDB descreve a chave completa como k + id, a PK vai junto
SELECT REPLACE(stat_description, ',', ' + ') AS secondary_index_columns
FROM mysql.innodb_index_stats
WHERE database_name = 'lab' AND table_name = 'bpt_1m' AND index_name = 'bpt_1m_k' AND stat_name = 'n_diff_pfx02';

-- @A [valor 21]  secundário, folha: k (8) + id (8) + 5 de cabeçalho. O valor guardado é a PK, não a linha
SELECT bytes_per_record, MAX(records) AS max_entries_per_leaf, COUNT(*) AS pages_in_memory
FROM bpt_pages
WHERE table_name = 'bpt_1m' AND index_name = 'bpt_1m_k' AND bytes_per_record <> 25
GROUP BY bytes_per_record;

-- @A [valor 25]  secundário, página interna: k + id como separador, mais 4 bytes do número da página filha
SELECT bytes_per_record, records FROM bpt_pages
WHERE table_name = 'bpt_1m' AND index_name = 'bpt_1m_k' AND is_root;
