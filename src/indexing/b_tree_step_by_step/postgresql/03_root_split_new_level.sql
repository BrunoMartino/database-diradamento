-- B-tree passo a passo · PostgreSQL · 03: split recursivo e split da raiz
--
-- 200.000 chaves inseridas uma a uma, em ordem crescente, anotando a chave
-- em que a altura mudou. A árvore só cresce quando a raiz se divide: aqui,
-- duas vezes em 200.000 inserções. Depois, as mesmas chaves em ordem
-- aleatória, para comparar a ocupação das folhas.
--
-- Rodar: tools/run src/indexing/b_tree_step_by_step/postgresql/03_root_split_new_level.sql

-- @setup
CREATE EXTENSION IF NOT EXISTS pageinspect;
CREATE EXTENSION IF NOT EXISTS pgstattuple;
DROP TABLE IF EXISTS bts_grow, bts_grow_random, bts_grow_events;
CREATE TABLE bts_grow (k bigint NOT NULL);
CREATE INDEX bts_grow_k ON bts_grow (k);
CREATE TABLE bts_grow_random (k bigint NOT NULL);
CREATE INDEX bts_grow_random_k ON bts_grow_random (k);
CREATE TABLE bts_grow_events (key_inserted bigint, new_level int, new_root bigint, index_pages bigint);
-- Insere as chaves uma a uma e registra cada vez que o nível da raiz (bt_metap) muda.
CREATE OR REPLACE FUNCTION bts_grow_insert(p_from bigint, p_to bigint) RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE
    v_level int := (SELECT level FROM bt_metap('bts_grow_k'));
    v_meta  record;
BEGIN
    FOR i IN p_from..p_to LOOP
        INSERT INTO bts_grow VALUES (i);
        SELECT level, root INTO v_meta FROM bt_metap('bts_grow_k');
        IF v_meta.level <> v_level THEN
            INSERT INTO bts_grow_events
            VALUES (i, v_meta.level, v_meta.root, pg_relation_size('bts_grow_k') / 8192 - 1);
            v_level := v_meta.level;
        END IF;
    END LOOP;
    RETURN p_to - p_from + 1;
END;
$$;

-- @A [valor 200000]  200.000 inserções, uma por vez, em ordem crescente
SELECT bts_grow_insert(1, 200000) AS keys_inserted;

-- @A [linhas 2]  a altura mudou só duas vezes, e nas duas a página raiz trocou: a árvore cresce por cima
SELECT key_inserted, new_level, new_root, index_pages FROM bts_grow_events ORDER BY key_inserted;

-- @A [valor 408]  o primeiro split da raiz (que ainda era folha) foi na 408ª chave
SELECT key_inserted FROM bts_grow_events WHERE new_level = 1;

-- @A [valor 149370]  o segundo veio quando a raiz interna encheu de separadores: um split de folha transbordou o pai, que era a raiz
SELECT key_inserted FROM bts_grow_events WHERE new_level = 2;

-- @A [linhas 3]  o resultado: todas as folhas no nível 0, nenhuma mais funda que as outras
SELECT btpo_level AS level, type, count(*) AS pages, sum(live_items) AS items,
       min(live_items) AS min_items, max(live_items) AS max_items
FROM bt_multi_page_stats('bts_grow_k', 1, -1)
GROUP BY btpo_level, type
ORDER BY btpo_level DESC;

-- @A [valor 546]  cada folha além da primeira nasceu de um split: 546 splits de folha para 200.000 inserções
SELECT leaf_pages - 1 AS leaf_splits, round(200000.0 / (leaf_pages - 1)) AS inserts_per_split
FROM pgstatindex('bts_grow_k');

-- @A [valor 200000]  as mesmas chaves em ordem aleatória (setseed fixa a ordem para o exemplo se repetir)
SELECT setseed(0.42);
INSERT INTO bts_grow_random SELECT g FROM generate_series(1, 200000) g ORDER BY random();
SELECT count(*) FROM bts_grow_random;

-- @A [linhas 2]  ordem crescente enche as folhas a 90%; ordem aleatória divide ao meio e deixa as folhas mais vazias
SELECT c.relname AS index, s.tree_level, s.leaf_pages, s.avg_leaf_density
FROM pg_class c
CROSS JOIN LATERAL pgstatindex(c.oid) s
WHERE c.relname IN ('bts_grow_k', 'bts_grow_random_k')
ORDER BY c.relname;

-- @A [valor > 547]  mais folhas para as mesmas 200.000 chaves
SELECT leaf_pages FROM pgstatindex('bts_grow_random_k');

-- @A [valor 0]  folhas abaixo da metade (uma página cheia tem 407 itens), sem contar a última: nenhuma
SELECT count(*) FILTER (WHERE live_items < 203 AND btpo_next <> 0) AS leaves_below_half,
       min(live_items) FILTER (WHERE btpo_next <> 0) AS emptiest_leaf_items,
       max(live_items) AS fullest_leaf_items
FROM bt_multi_page_stats('bts_grow_random_k', 1, -1)
WHERE type = 'l';

-- @A [valor < 203]  a exceção é a última folha: o split da ponta direita deixa a página nova quase vazia, à espera das próximas chaves
SELECT live_items AS last_leaf_items
FROM bt_multi_page_stats('bts_grow_random_k', 1, -1)
WHERE type = 'l' AND btpo_next = 0;
