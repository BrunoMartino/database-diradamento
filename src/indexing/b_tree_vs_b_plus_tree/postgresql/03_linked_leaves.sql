-- B-tree vs. B+ tree · PostgreSQL · 03: folhas ligadas
--
-- Cada folha guarda o número da folha anterior (btpo_prev) e da próxima
-- (btpo_next). Partindo da folha mais à esquerda e seguindo só btpo_next,
-- chega-se a todas as folhas, em ordem de chave, sem voltar à raiz.
-- Pressupõe 00_setup.sql.
--
-- Rodar: tools/run src/indexing/b_tree_vs_b_plus_tree/postgresql/03_linked_leaves.sql

-- @A [linhas 4]  as quatro primeiras folhas: btpo_next de uma é o blkno da seguinte (0 = não há)
SELECT blkno, type, live_items, btpo_prev, btpo_next
FROM bt_multi_page_stats('bpt_1m_id', 1, -1)
WHERE type = 'l'
ORDER BY blkno
LIMIT 4;

-- @A [valor 2733]  seguindo só o ponteiro para a próxima folha, a partir da primeira
WITH RECURSIVE chain AS (
    SELECT s.blkno, s.btpo_next
    FROM bt_multi_page_stats('bpt_1m_id', 1, -1) s
    WHERE s.type = 'l' AND s.btpo_prev = 0
    UNION ALL
    SELECT s.blkno, s.btpo_next
    FROM chain c
    CROSS JOIN LATERAL bt_page_stats('bpt_1m_id', c.btpo_next) s
    WHERE c.btpo_next <> 0
)
SELECT count(*) AS leaves_reached, count(DISTINCT blkno) AS distinct_leaves FROM chain;

-- @A [valor 2733]  é o total de folhas do índice: a corrente passa por todas
SELECT leaf_pages FROM pgstatindex('bpt_1m_id');

-- @A [valor 1000000]  e as chaves saem em ordem: a primeira chave de cada folha é maior que a última da folha anterior
WITH RECURSIVE chain AS (
    SELECT s.blkno, s.btpo_next, s.live_items, 1 AS position
    FROM bt_multi_page_stats('bpt_1m_id', 1, -1) s
    WHERE s.type = 'l' AND s.btpo_prev = 0
    UNION ALL
    SELECT s.blkno, s.btpo_next, s.live_items, c.position + 1
    FROM chain c
    CROSS JOIN LATERAL bt_page_stats('bpt_1m_id', c.btpo_next) s
    WHERE c.btpo_next <> 0
), edges AS (
    -- Em folha que não é a última, o item 1 é a "high key"; a primeira chave de verdade é o item 2.
    SELECT c.position, min(bpt_key(i.data)) AS first_key, max(bpt_key(i.data)) AS last_key
    FROM chain c
    CROSS JOIN LATERAL bt_page_items('bpt_1m_id', c.blkno) i
    WHERE i.itemoffset IN (CASE WHEN c.btpo_next = 0 THEN 1 ELSE 2 END, c.live_items)
    GROUP BY c.position
)
SELECT max(last_key) AS last_key_of_the_chain,
       bool_and(first_key > previous_last) AS always_ascending
FROM (SELECT first_key, last_key, lag(last_key, 1, 0::bigint) OVER (ORDER BY position) AS previous_last FROM edges) e;

-- @A [valor 10]  no PostgreSQL os níveis internos também são ligados (10 páginas no nível 1)
WITH RECURSIVE chain AS (
    SELECT s.blkno, s.btpo_next
    FROM bt_multi_page_stats('bpt_1m_id', 1, -1) s
    WHERE s.btpo_level = 1 AND s.btpo_prev = 0
    UNION ALL
    SELECT s.blkno, s.btpo_next
    FROM chain c
    CROSS JOIN LATERAL bt_page_stats('bpt_1m_id', c.btpo_next) s
    WHERE c.btpo_next <> 0
)
SELECT count(*) AS level_1_pages_reached FROM chain;
