-- B-tree passo a passo · PostgreSQL · 01: busca
--
-- A descida da raiz até a folha, refeita à mão com o pageinspect: em cada
-- página interna escolhe-se o último separador menor ou igual à chave e
-- segue-se o ponteiro dele. Uma página por nível, e a folha tem a chave.
--
-- Rodar: tools/run src/indexing/b_tree_step_by_step/postgresql/01_search.sql

-- @setup
CREATE EXTENSION IF NOT EXISTS pageinspect;
DROP TABLE IF EXISTS bts_search;
CREATE TABLE bts_search (k bigint NOT NULL);
INSERT INTO bts_search SELECT g FROM generate_series(1, 200000) g;
CREATE INDEX bts_search_k ON bts_search (k);
VACUUM (ANALYZE) bts_search;
-- O pageinspect mostra a chave em bytes ("6f 01 00 00 00 00 00 00", little-endian). Esta função devolve o bigint.
CREATE OR REPLACE FUNCTION bts_key(data text) RETURNS bigint LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE WHEN length(data) = 23
           THEN ('x' || substr(data, 22, 2) || substr(data, 19, 2) || substr(data, 16, 2) || substr(data, 13, 2)
                     || substr(data, 10, 2) || substr(data, 7, 2) || substr(data, 4, 2) || substr(data, 1, 2))::bit(64)::bigint
           END;
$$;
-- Desce da raiz até a folha onde a chave tem de estar. Em página que não é a última do nível, o item 1 é a
-- "high key" (limite superior da página), não um filho. O primeiro filho de uma página interna não tem chave:
-- vale "menos infinito".
CREATE OR REPLACE FUNCTION bts_descend(p_index text, p_key bigint)
RETURNS TABLE (level int, page bigint, kind text, items int, separator_followed bigint, key_found bigint)
LANGUAGE plpgsql AS $$
DECLARE
    v_page  bigint := (SELECT m.root FROM bt_metap(p_index) m);
    v_stats record;
    v_next  record;
BEGIN
    LOOP
        SELECT s.type, s.btpo_level, s.live_items, s.btpo_next INTO v_stats FROM bt_page_stats(p_index, v_page) s;
        IF v_stats.type = 'l' THEN
            RETURN QUERY
            SELECT v_stats.btpo_level::int, v_page, 'folha'::text, v_stats.live_items::int, NULL::bigint,
                   (SELECT bts_key(i.data) FROM bt_page_items(p_index, v_page) i
                    WHERE i.htid IS NOT NULL AND bts_key(i.data) = p_key LIMIT 1);
            RETURN;
        END IF;
        SELECT (i.ctid::text::point)[0]::bigint AS child, bts_key(i.data) AS separator INTO v_next
        FROM bt_page_items(p_index, v_page) i
        WHERE i.itemoffset >= CASE WHEN v_stats.btpo_next = 0 THEN 1 ELSE 2 END
          AND (i.data = '' OR bts_key(i.data) <= p_key)
        ORDER BY bts_key(i.data) DESC NULLS LAST
        LIMIT 1;
        RETURN QUERY
        SELECT v_stats.btpo_level::int, v_page, CASE WHEN v_stats.type = 'r' THEN 'raiz' ELSE 'interna' END,
               v_stats.live_items::int, v_next.separator, NULL::bigint;
        v_page := v_next.child;
    END LOOP;
END;
$$;

-- Quantas páginas (buffers) uma consulta tocou, segundo o EXPLAIN (ANALYZE, BUFFERS).
CREATE OR REPLACE FUNCTION bts_buffers(query text) RETURNS int LANGUAGE plpgsql AS $$
DECLARE
    plan json;
BEGIN
    EXECUTE 'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) ' || query INTO plan;
    RETURN (plan -> 0 -> 'Plan' ->> 'Shared Hit Blocks')::int
         + (plan -> 0 -> 'Plan' ->> 'Shared Read Blocks')::int;
END;
$$;

-- @A [valor 2]  200.000 chaves: a raiz está no nível 2 (raiz, um nível interno, folhas)
SELECT level, root FROM bt_metap('bts_search_k');

-- @A [linhas 2]  a raiz: o primeiro filho não tem chave (tudo que é menor que o separador seguinte), o segundo começa em 103.945
SELECT itemoffset, bts_key(data) AS separator, ctid AS child_page
FROM bt_page_items('bts_search_k', (SELECT root FROM bt_metap('bts_search_k')));

-- @A [linhas 3]  buscar 123.456: três páginas, uma por nível
SELECT * FROM bts_descend('bts_search_k', 123456);

-- @A [valor 123456]  a última página visitada é a folha, e a chave está nela
SELECT key_found FROM bts_descend('bts_search_k', 123456) WHERE kind = 'folha';

-- @A [valor NULL]  chave que não existe: a busca desce até a folha do mesmo jeito e só lá descobre que não há
SELECT key_found FROM bts_descend('bts_search_k', 200001) WHERE kind = 'folha';

-- @A  aquecimento: a primeira busca de uma conexão também lê a metapágina do índice
SELECT k FROM bts_search WHERE k = 1;

-- @A  a busca de verdade toca as mesmas 3 páginas do índice, mais 1 do mapa de visibilidade
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT k FROM bts_search WHERE k = 123456;

-- @A [valor 4]
SELECT bts_buffers('SELECT k FROM bts_search WHERE k = 123456') AS pages_touched;
