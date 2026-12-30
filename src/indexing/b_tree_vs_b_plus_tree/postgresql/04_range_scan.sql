-- B-tree vs. B+ tree · PostgreSQL · 04: range anda pelas folhas
--
-- 5.000 chaves pedidas de duas formas: como faixa (BETWEEN) e como 5.000
-- buscas pontuais (= ANY). A faixa desce a árvore uma vez e segue pelas
-- folhas ligadas; cada busca pontual desce da raiz de novo.
-- Pressupõe 00_setup.sql.
--
-- Rodar: tools/run src/indexing/b_tree_vs_b_plus_tree/postgresql/04_range_scan.sql

-- @A  faixa de 5.000 chaves vizinhas: um index-only scan, poucas páginas
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT id FROM bpt_1m WHERE id BETWEEN 500001 AND 505000;

-- @A [valor < 30]  páginas tocadas pela faixa: a descida (3) mais as folhas vizinhas
SELECT bpt_buffers('SELECT id FROM bpt_1m WHERE id BETWEEN 500001 AND 505000') AS pages_touched;

-- @A  as mesmas 5.000 chaves pedidas uma a uma
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT id FROM bpt_1m WHERE id = ANY (ARRAY(SELECT generate_series(500001, 505000))::bigint[]);

-- @A [valor >= 15000]  cada elemento da lista desce da raiz de novo: 3 páginas por chave
SELECT bpt_buffers('SELECT id FROM bpt_1m WHERE id = ANY (ARRAY(SELECT generate_series(500001, 505000))::bigint[])') AS pages_touched;

-- @A [valor >= 15000]  5.000 chaves espalhadas (uma a cada 200): o mesmo custo, 5.000 descidas
SELECT bpt_buffers('SELECT id FROM bpt_1m WHERE id = ANY (ARRAY(SELECT g * 200 FROM generate_series(1, 5000) g)::bigint[])') AS pages_touched;

-- @A [valor 4]  uma busca pontual sozinha: raiz, página interna, folha e mapa de visibilidade
SELECT bpt_buffers('SELECT id FROM bpt_1m WHERE id = 500001') AS pages_touched;
