-- B-tree vs. B+ tree · PostgreSQL · 01: árvore larga e baixa
--
-- Quantos níveis tem o índice de 1 milhão e de 10 milhões de chaves bigint,
-- quantas páginas são folha e quantas páginas uma busca pontual toca.
-- Pressupõe 00_setup.sql.
--
-- Rodar: tools/run src/indexing/b_tree_vs_b_plus_tree/postgresql/01_wide_and_shallow.sql

-- @A [valor 2]  1 milhão de chaves: a raiz está no nível 2, ou seja, 3 níveis de páginas
SELECT tree_level, internal_pages, leaf_pages, pg_size_pretty(index_size) AS size
FROM pgstatindex('bpt_1m_id');

-- @A [valor 2]  10 milhões de chaves: dez vezes mais folhas, a mesma altura
SELECT tree_level, internal_pages, leaf_pages, pg_size_pretty(index_size) AS size
FROM pgstatindex('bpt_10m_id');

-- @A [linhas 3]  o que há em cada nível: 1 raiz, poucas páginas internas, milhares de folhas
SELECT btpo_level AS level, type, count(*) AS pages, round(avg(live_items)) AS avg_items_per_page
FROM bt_multi_page_stats('bpt_10m_id', 1, -1)
GROUP BY btpo_level, type
ORDER BY btpo_level DESC;

-- @A [valor >= 99]  as folhas são mais de 99% das páginas do índice (1 milhão)
SELECT round(100.0 * leaf_pages / (leaf_pages + internal_pages), 2) AS pct_leaf_pages
FROM pgstatindex('bpt_1m_id');

-- @A [valor >= 99]  e também com 10 milhões
SELECT round(100.0 * leaf_pages / (leaf_pages + internal_pages), 2) AS pct_leaf_pages
FROM pgstatindex('bpt_10m_id');

-- @A  aquecimento: a primeira busca de uma conexão também lê a metapágina do índice, onde fica o endereço da raiz
SELECT id FROM bpt_10m WHERE id = 1;

-- @A [valor 4]  buscar 1 chave em 10 milhões toca 4 páginas: 3 do índice (uma por nível) e 1 do mapa de visibilidade
SELECT bpt_buffers('SELECT id FROM bpt_10m WHERE id = 7654321') AS pages_touched;

-- @A  o plano dessa busca
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT id FROM bpt_10m WHERE id = 7654321;
