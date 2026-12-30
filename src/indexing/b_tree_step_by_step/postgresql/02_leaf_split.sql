-- B-tree passo a passo · PostgreSQL · 02: inserção, split e promoção
--
-- Um índice vazio recebe chaves até a primeira página encher. A chave
-- seguinte divide a página, o separador sobe para uma raiz nova e a árvore
-- ganha um nível. Depois, um split no meio da árvore. No PostgreSQL uma
-- página de 8 kB guarda 407 chaves bigint, não 4.
--
-- Rodar: tools/run src/indexing/b_tree_step_by_step/postgresql/02_leaf_split.sql

-- @setup
CREATE EXTENSION IF NOT EXISTS pageinspect;
DROP TABLE IF EXISTS bts_split;
CREATE TABLE bts_split (k bigint NOT NULL);
CREATE INDEX bts_split_k ON bts_split (k);
CREATE OR REPLACE FUNCTION bts_key(data text) RETURNS bigint LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE WHEN length(data) = 23
           THEN ('x' || substr(data, 22, 2) || substr(data, 19, 2) || substr(data, 16, 2) || substr(data, 13, 2)
                     || substr(data, 10, 2) || substr(data, 7, 2) || substr(data, 4, 2) || substr(data, 1, 2))::bit(64)::bigint
           END;
$$;

-- @A [valor 0]  índice vazio: ainda não existe nem a página raiz (root = 0)
SELECT root, level FROM bt_metap('bts_split_k');

-- @A [valor 407]  407 chaves (10, 20, ..., 4070): cabem todas numa página só, que é raiz e folha ao mesmo tempo
INSERT INTO bts_split SELECT g * 10 FROM generate_series(1, 407) g;
SELECT s.live_items AS keys_in_root, s.free_size AS free_bytes, s.type, m.level
FROM bt_metap('bts_split_k') m, bt_page_stats('bts_split_k', m.root) s;

-- @A [valor 1]  a 408ª chave não cabe: a página se divide, nasce uma raiz nova e a árvore ganha um nível
INSERT INTO bts_split VALUES (4080);
SELECT level, root FROM bt_metap('bts_split_k');

-- @A [linhas 3]  três páginas: a raiz nova (nível 1) e as duas partes da folha antiga, ligadas entre si
SELECT blkno, type, btpo_level AS level, live_items, btpo_prev, btpo_next
FROM bt_multi_page_stats('bts_split_k', 1, -1)
ORDER BY btpo_level DESC, btpo_prev;

-- @A [valor 3670]  a raiz nova tem dois filhos; o separador promovido é 3670
SELECT max(bts_key(data)) AS promoted_separator, count(*) AS children
FROM bt_page_items('bts_split_k', (SELECT root FROM bt_metap('bts_split_k')));

-- @A [valor 3670]  a chave 3670 não saiu da folha: é a primeira chave da folha da direita. O que subiu foi uma cópia
SELECT min(bts_key(i.data)) AS first_key, max(bts_key(i.data)) AS last_key, count(*) AS keys
FROM bt_multi_page_stats('bts_split_k', 1, -1) s
CROSS JOIN LATERAL bt_page_items('bts_split_k', s.blkno) i
WHERE s.type = 'l' AND s.btpo_next = 0 AND i.htid IS NOT NULL;

-- @A [valor 366]  a folha da esquerda ficou com 366 chaves e a da direita com 42: inserção crescente não divide ao meio
SELECT count(*) AS keys, min(bts_key(i.data)) AS first_key, max(bts_key(i.data)) AS last_key
FROM bt_multi_page_stats('bts_split_k', 1, -1) s
CROSS JOIN LATERAL bt_page_items('bts_split_k', s.blkno) i
WHERE s.type = 'l' AND s.btpo_prev = 0 AND i.htid IS NOT NULL;

-- @A [valor 3]  agora chaves no meio da folha da esquerda (1001, 1003, ..., 1079): 40 cabem, continua com 3 páginas
INSERT INTO bts_split SELECT g FROM generate_series(1001, 1079, 2) g;
SELECT count(*) AS pages, max(live_items) AS fullest_page_items FROM bt_multi_page_stats('bts_split_k', 1, -1);

-- @A [valor 4]  a 41ª não cabe: split de uma folha que não é a última
INSERT INTO bts_split VALUES (1081);
SELECT count(*) AS pages FROM bt_multi_page_stats('bts_split_k', 1, -1);

-- @A [linhas 3]  desta vez a divisão foi ao meio, e a raiz só ganhou mais um separador (não houve split em cima)
SELECT s.blkno, count(i.htid) AS keys, min(bts_key(i.data)) FILTER (WHERE i.htid IS NOT NULL) AS first_key,
       max(bts_key(i.data)) FILTER (WHERE i.htid IS NOT NULL) AS last_key, s.btpo_prev, s.btpo_next
FROM bt_multi_page_stats('bts_split_k', 1, -1) s
CROSS JOIN LATERAL bt_page_items('bts_split_k', s.blkno) i
WHERE s.type = 'l'
GROUP BY s.blkno, s.btpo_prev, s.btpo_next
ORDER BY first_key;

-- @A [linhas 3]  a raiz depois do segundo split: três filhos, dois separadores
SELECT itemoffset, bts_key(data) AS separator, ctid AS child_page
FROM bt_page_items('bts_split_k', (SELECT root FROM bt_metap('bts_split_k')));

-- @A [valor 1]  a altura não mudou: só split da raiz acrescenta nível
SELECT level FROM bt_metap('bts_split_k');
