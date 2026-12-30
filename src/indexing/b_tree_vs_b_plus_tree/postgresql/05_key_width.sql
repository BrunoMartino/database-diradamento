-- B-tree vs. B+ tree · PostgreSQL · 05: chave mais larga, árvore maior
--
-- O mesmo milhão de linhas indexado por chaves de larguras diferentes. O
-- grau da árvore não é fixo: sai do tamanho da página (8 kB) dividido pelo
-- tamanho da chave. Pressupõe 00_setup.sql.
--
-- Rodar: tools/run src/indexing/b_tree_vs_b_plus_tree/postgresql/05_key_width.sql

-- @A [linhas 4]  bigint (8 bytes), uuid (16 bytes), uuid em texto (36 caracteres) e texto de 192 caracteres
SELECT c.relname AS index, s.tree_level, s.internal_pages, s.leaf_pages,
       pg_size_pretty(s.index_size) AS size,
       round(100.0 * s.leaf_pages / (s.leaf_pages + s.internal_pages), 2) AS pct_leaf_pages
FROM pg_class c
CROSS JOIN LATERAL pgstatindex(c.oid) s
WHERE c.relname LIKE 'bpt\_keys\_%' AND c.relkind = 'i'
ORDER BY s.index_size;

-- @A [valor 2]  chave bigint: raiz no nível 2
SELECT tree_level FROM pgstatindex('bpt_keys_bigint');

-- @A [valor 2]  uuid em texto: a mesma altura, com 2,6 vezes mais páginas
SELECT tree_level FROM pgstatindex('bpt_keys_uuid_text');

-- @A [valor 4]  texto de 192 caracteres: raiz no nível 4, dois níveis a mais para o mesmo milhão de linhas
SELECT tree_level FROM pgstatindex('bpt_keys_long');

-- @A [linhas 5]  por quê: com chave de 192 caracteres cabem 35 itens por folha e 28 por página interna
SELECT btpo_level AS level, type, count(*) AS pages,
       round(avg(live_items)) AS avg_items_per_page, round(avg(avg_item_size)) AS avg_item_bytes
FROM bt_multi_page_stats('bpt_keys_long', 1, -1)
GROUP BY btpo_level, type
ORDER BY btpo_level DESC;

-- @A [linhas 3]  com bigint: 367 itens por folha e 274 por página interna
SELECT btpo_level AS level, type, count(*) AS pages,
       round(avg(live_items)) AS avg_items_per_page, round(avg(avg_item_size)) AS avg_item_bytes
FROM bt_multi_page_stats('bpt_keys_bigint', 1, -1)
GROUP BY btpo_level, type
ORDER BY btpo_level DESC;

-- @A [valor > 10]  o índice da chave longa é mais de 10 vezes maior que o da chave bigint
SELECT round(pg_relation_size('bpt_keys_long')::numeric / pg_relation_size('bpt_keys_bigint'), 1) AS times_bigger;

-- @A [valor < 97]  e a fatia de páginas folha cai de 99,6% para 96,3%: há mais páginas internas para manter em memória
SELECT round(100.0 * leaf_pages / (leaf_pages + internal_pages), 2) AS pct_leaf_pages
FROM pgstatindex('bpt_keys_long');
