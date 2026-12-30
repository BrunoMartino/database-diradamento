-- B-tree vs. B+ tree · PostgreSQL · 02: o valor só mora na folha
--
-- Página interna guarda separador e ponteiro para a página filha. O ponteiro
-- para a linha (TID do heap) só aparece nas folhas. O separador é uma cópia:
-- a mesma chave está no pai e na folha. Pressupõe 00_setup.sql.
--
-- Rodar: tools/run src/indexing/b_tree_vs_b_plus_tree/postgresql/02_values_only_in_leaves.sql

-- @A [valor btree]  o PostgreSQL chama o método de acesso deste índice de btree
SELECT am.amname AS access_method, c.relname AS index
FROM pg_class c JOIN pg_am am ON am.oid = c.relam
WHERE c.relname = 'bpt_1m_id';

-- @A [linhas 10]  a raiz: cada item aponta para uma página filha do índice; htid (ponteiro para o heap) vem vazio
SELECT itemoffset, ctid AS child_page, bpt_key(data) AS separator, htid AS heap_tid
FROM bt_page_items('bpt_1m_id', (SELECT root FROM bt_metap('bpt_1m_id')));

-- @A [valor 0]  nenhuma página interna (raiz inclusive) guarda ponteiro para o heap
SELECT count(i.htid) AS heap_pointers, count(*) AS items, count(DISTINCT s.blkno) AS internal_pages
FROM bt_multi_page_stats('bpt_1m_id', 1, -1) s
CROSS JOIN LATERAL bt_page_items('bpt_1m_id', s.blkno) i
WHERE s.type IN ('r', 'i');

-- @A [valor 1000000]  as folhas guardam um ponteiro para o heap por linha da tabela
SELECT count(i.htid) AS heap_pointers, count(DISTINCT s.blkno) AS leaf_pages
FROM bt_multi_page_stats('bpt_1m_id', 1, -1) s
CROSS JOIN LATERAL bt_page_items('bpt_1m_id', s.blkno) i
WHERE s.type = 'l';

-- @A [valor 367]  primeiro separador com chave da página interna mais à esquerda: 367, apontando para a 2ª folha
SELECT bpt_key(i.data) AS separator, i.ctid AS child_page, i.htid AS heap_tid
FROM bt_multi_page_stats('bpt_1m_id', 1, -1) s
CROSS JOIN LATERAL bt_page_items('bpt_1m_id', s.blkno) i
WHERE s.btpo_level = 1 AND s.btpo_prev = 0 AND i.htid IS NULL AND i.data <> ''
ORDER BY bpt_key(i.data)
LIMIT 1;

-- @A [valor 367]  seguindo esse ponteiro até a folha: a chave 367 está lá de novo, agora com o TID da linha. Chave duplicada
WITH separator AS (
    SELECT bpt_key(i.data) AS key, (i.ctid::text::point)[0]::bigint AS child_page
    FROM bt_multi_page_stats('bpt_1m_id', 1, -1) s
    CROSS JOIN LATERAL bt_page_items('bpt_1m_id', s.blkno) i
    WHERE s.btpo_level = 1 AND s.btpo_prev = 0 AND i.htid IS NULL AND i.data <> ''
    ORDER BY bpt_key(i.data)
    LIMIT 1
)
SELECT bpt_key(l.data) AS key_in_leaf, l.htid AS heap_tid, separator.child_page AS leaf_page
FROM separator
CROSS JOIN LATERAL bt_page_items('bpt_1m_id', separator.child_page) l
WHERE l.htid IS NOT NULL AND bpt_key(l.data) = separator.key;

-- @A [valor True]  e o TID guardado na folha é o endereço físico (ctid) dessa linha no heap
WITH separator AS (
    SELECT bpt_key(i.data) AS key, (i.ctid::text::point)[0]::bigint AS child_page
    FROM bt_multi_page_stats('bpt_1m_id', 1, -1) s
    CROSS JOIN LATERAL bt_page_items('bpt_1m_id', s.blkno) i
    WHERE s.btpo_level = 1 AND s.btpo_prev = 0 AND i.htid IS NULL AND i.data <> ''
    ORDER BY bpt_key(i.data)
    LIMIT 1
)
SELECT t.ctid = l.htid AS same_address, t.ctid AS row_ctid, l.htid AS tid_in_leaf
FROM separator
CROSS JOIN LATERAL bt_page_items('bpt_1m_id', separator.child_page) l
JOIN bpt_1m t ON t.id = separator.key
WHERE l.htid IS NOT NULL AND bpt_key(l.data) = separator.key;

-- @A [linhas 3]  índice com INCLUDE (payload): o payload engorda só as folhas
SELECT btpo_level AS level, type, count(*) AS pages,
       round(avg(avg_item_size)) AS avg_item_bytes, round(avg(live_items)) AS avg_items_per_page
FROM bt_multi_page_stats('bpt_cover_id_incl', 1, -1)
GROUP BY btpo_level, type
ORDER BY btpo_level DESC;

-- @A [valor < 20]  item de página interna do índice com INCLUDE: só o separador
SELECT round(avg(avg_item_size)) AS internal_item_bytes
FROM bt_multi_page_stats('bpt_cover_id_incl', 1, -1) WHERE type IN ('r', 'i');

-- @A [valor > 40]  item de folha do mesmo índice: separador mais o payload de 32 caracteres
SELECT round(avg(avg_item_size)) AS leaf_item_bytes
FROM bt_multi_page_stats('bpt_cover_id_incl', 1, -1) WHERE type = 'l';
