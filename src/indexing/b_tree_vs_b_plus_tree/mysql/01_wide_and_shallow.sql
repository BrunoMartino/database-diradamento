-- B-tree vs. B+ tree · MySQL · 01: árvore larga e baixa
--
-- Quantas páginas folha e quantas páginas internas tem o índice clustered
-- (a PK) com 1 milhão e com 10 milhões de linhas. O InnoDB não expõe o
-- nível de cada página por SQL; a altura sai da contagem: a raiz tem um
-- registro por página filha, e as páginas internas abaixo dela têm, somadas,
-- um registro por folha. (n_leaf_pages, em mysql.innodb_index_stats, conta as
-- páginas reservadas para folhas e pode passar da contagem real em poucas
-- unidades; por isso a conferência aceita diferença de até 5 páginas.)
-- Pressupõe 00_setup.sql.
--
-- Rodar: tools/run src/indexing/b_tree_vs_b_plus_tree/mysql/01_wide_and_shallow.sql

-- @A [linhas 3]  folhas e páginas reservadas por índice (mysql.innodb_index_stats)
SELECT table_name, index_name,
       MAX(CASE WHEN stat_name = 'n_leaf_pages' THEN stat_value END) AS leaf_pages,
       MAX(CASE WHEN stat_name = 'size' THEN stat_value END) AS pages_reserved
FROM mysql.innodb_index_stats
WHERE database_name = 'lab' AND table_name IN ('bpt_1m', 'bpt_10m') AND stat_name IN ('n_leaf_pages', 'size')
GROUP BY table_name, index_name
ORDER BY table_name, index_name;

-- @A [valor 1000]  1.000 buscas pela PK, espalhadas, trazem para a memória a raiz e todas as páginas internas
SET SESSION cte_max_recursion_depth = 10000;
WITH RECURSIVE s (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM s WHERE n < 1000)
SELECT COUNT(t.pad) FROM s JOIN bpt_1m t ON t.id = s.n * 1000;

-- @A [valor 5]  1 milhão de linhas: a raiz da PK tem 5 registros, um por página filha
SELECT records AS root_records, bytes_per_record
FROM bpt_pages WHERE table_name = 'bpt_1m' AND index_name = 'PRIMARY' AND is_root;

-- @A [valor 5]  abaixo da raiz há 5 páginas com registros do mesmo tamanho (17 bytes): o nível interno
SELECT COUNT(*) AS internal_pages, SUM(records) AS records_in_them, MAX(records) AS max_records_per_page
FROM bpt_pages
WHERE table_name = 'bpt_1m' AND index_name = 'PRIMARY' AND NOT is_root AND bytes_per_record = 17;

-- @A [valor 1]  e os registros dessas 5 páginas somam o número de folhas: raiz, 1 nível interno, folhas = 3 níveis
SELECT ABS(SUM(p.records) - MAX(l.stat_value)) <= 5 AS one_record_per_leaf,
       SUM(p.records) AS records_in_internal_pages, MAX(l.stat_value) AS n_leaf_pages
FROM bpt_pages p
JOIN mysql.innodb_index_stats l ON l.database_name = 'lab' AND l.table_name = p.table_name
                               AND l.index_name = p.index_name AND l.stat_name = 'n_leaf_pages'
WHERE p.table_name = 'bpt_1m' AND p.index_name = 'PRIMARY' AND NOT p.is_root AND p.bytes_per_record = 17;

-- @A [valor >= 99]  fatia de páginas folha na PK de 1 milhão de linhas
SELECT ROUND(100 * l.stat_value / (l.stat_value + 1 + r.records), 2) AS pct_leaf_pages
FROM mysql.innodb_index_stats l
JOIN bpt_pages r ON r.table_name = 'bpt_1m' AND r.index_name = 'PRIMARY' AND r.is_root
WHERE l.database_name = 'lab' AND l.table_name = 'bpt_1m' AND l.index_name = 'PRIMARY' AND l.stat_name = 'n_leaf_pages';

-- @A [valor 1000]  o mesmo para 10 milhões: 1.000 buscas espalhadas
WITH RECURSIVE s (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM s WHERE n < 1000)
SELECT COUNT(t.k) FROM s JOIN bpt_10m t ON t.id = s.n * 10000;

-- @A [valor > 5]  10 milhões de linhas: a raiz tem mais registros, mas continua sendo uma página só
SELECT records AS root_records, bytes_per_record
FROM bpt_pages WHERE table_name = 'bpt_10m' AND index_name = 'PRIMARY' AND is_root;

-- @A [valor 1]  uma página interna por registro da raiz: ainda há um único nível interno
SELECT COUNT(*) = (SELECT records FROM bpt_pages WHERE table_name = 'bpt_10m' AND index_name = 'PRIMARY' AND is_root) AS one_page_per_root_record,
       COUNT(*) AS internal_pages
FROM bpt_pages
WHERE table_name = 'bpt_10m' AND index_name = 'PRIMARY' AND NOT is_root AND bytes_per_record = 17;

-- @A [valor 1]  e elas somam um registro por folha: dez vezes mais linhas, os mesmos 3 níveis
SELECT ABS(SUM(p.records) - MAX(l.stat_value)) <= 5 AS one_record_per_leaf,
       SUM(p.records) AS records_in_internal_pages, MAX(l.stat_value) AS n_leaf_pages
FROM bpt_pages p
JOIN mysql.innodb_index_stats l ON l.database_name = 'lab' AND l.table_name = p.table_name
                               AND l.index_name = p.index_name AND l.stat_name = 'n_leaf_pages'
WHERE p.table_name = 'bpt_10m' AND p.index_name = 'PRIMARY' AND NOT p.is_root AND p.bytes_per_record = 17;

-- @A [valor >= 99]  fatia de páginas folha na PK de 10 milhões de linhas
SELECT ROUND(100 * l.stat_value / (l.stat_value + 1 + r.records), 2) AS pct_leaf_pages
FROM mysql.innodb_index_stats l
JOIN bpt_pages r ON r.table_name = 'bpt_10m' AND r.index_name = 'PRIMARY' AND r.is_root
WHERE l.database_name = 'lab' AND l.table_name = 'bpt_10m' AND l.index_name = 'PRIMARY' AND l.stat_name = 'n_leaf_pages';
