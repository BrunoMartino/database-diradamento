-- B-tree passo a passo · PostgreSQL · 04: deleção
--
-- O algoritmo didático corrige a página que fica abaixo da metade com borrow
-- ou merge. O PostgreSQL não faz nenhum dos dois: o DELETE nem toca o
-- índice, o VACUUM remove as entradas e só retira da árvore a página que
-- ficou totalmente vazia. Página quase vazia fica onde está, e a altura
-- registrada da árvore não diminui.
--
-- Rodar: tools/run src/indexing/b_tree_step_by_step/postgresql/04_delete_and_vacuum.sql

-- @setup
CREATE EXTENSION IF NOT EXISTS pageinspect;
CREATE EXTENSION IF NOT EXISTS pgstattuple;
DROP TABLE IF EXISTS bts_del;
-- autovacuum desligado nesta tabela para o "antes do VACUUM" não depender de quando ele passa.
CREATE TABLE bts_del (k bigint NOT NULL) WITH (autovacuum_enabled = off);
INSERT INTO bts_del SELECT g FROM generate_series(1, 200000) g;
CREATE INDEX bts_del_k ON bts_del (k);

-- @A [valor 547]  ponto de partida: 200.000 chaves em 547 folhas, 90% cheias
SELECT leaf_pages, internal_pages, deleted_pages, avg_leaf_density, tree_level,
       pg_size_pretty(index_size) AS size
FROM pgstatindex('bts_del_k');

-- @A [valor 180000]  apaga 9 de cada 10 chaves, espalhadas: toda folha perde 90% do conteúdo
DELETE FROM bts_del WHERE k % 10 <> 0;
SELECT 200000 - count(*) AS rows_deleted FROM bts_del;

-- @A [valor 200000]  o DELETE não mexeu no índice: as 200.000 entradas continuam nas folhas
SELECT sum(live_items) - count(*) FILTER (WHERE btpo_next <> 0) AS index_entries, count(*) AS leaf_pages
FROM bt_multi_page_stats('bts_del_k', 1, -1)
WHERE type = 'l';

-- @A [valor 547]  depois do VACUUM as entradas saem, mas as 547 folhas continuam lá
VACUUM bts_del;
SELECT leaf_pages, internal_pages, deleted_pages, avg_leaf_density, tree_level,
       pg_size_pretty(index_size) AS size
FROM pgstatindex('bts_del_k');

-- @A [valor < 50]  cada folha com 17 a 38 itens, de 407 possíveis: muito abaixo da metade, sem borrow e sem merge
SELECT max(live_items) AS fullest_leaf_items, min(live_items) AS emptiest_leaf_items
FROM bt_multi_page_stats('bts_del_k', 1, -1)
WHERE type = 'l';

-- @A [valor 0]  agora uma faixa inteira (50.000 a 150.000): antes do VACUUM, nenhuma página sai
DELETE FROM bts_del WHERE k BETWEEN 50000 AND 150000;
SELECT deleted_pages, leaf_pages FROM pgstatindex('bts_del_k');

-- @A [valor > 250]  o VACUUM encontra folhas sem nenhuma entrada e as retira da árvore (deleted_pages)
VACUUM bts_del;
SELECT deleted_pages, leaf_pages, pg_size_pretty(index_size) AS size FROM pgstatindex('bts_del_k');

-- @A [linhas 4]  as páginas retiradas (tipo d) continuam no arquivo, vazias, esperando reuso
SELECT btpo_level AS level, type, count(*) AS pages, sum(live_items) AS items
FROM bt_multi_page_stats('bts_del_k', 1, -1)
GROUP BY btpo_level, type
ORDER BY btpo_level DESC, type;

-- @A [valor 101]  apaga quase tudo: sobram as 101 últimas chaves
DELETE FROM bts_del WHERE k < 199000;
VACUUM bts_del;
SELECT count(*) FROM bts_del;

-- @A [valor 2]  a altura registrada continua 2: a árvore do PostgreSQL não perde nível
SELECT level, root, fastlevel, fastroot FROM bt_metap('bts_del_k');

-- @A [valor 1]  o que muda é o "fast root" da metapágina: a raiz ficou com um filho só, e ele passa a apontar para a página do nível de baixo
SELECT fastlevel, fastroot <> root AS fast_root_is_below_the_root FROM bt_metap('bts_del_k');

-- @A [valor True]  o arquivo do índice não encolheu
SELECT pg_relation_size('bts_del_k') >= 547 * 8192 AS same_size_or_bigger,
       pg_size_pretty(pg_relation_size('bts_del_k')) AS size, leaf_pages, deleted_pages
FROM pgstatindex('bts_del_k');

-- @A [valor True]  100.000 chaves novas: as folhas novas saem das páginas retiradas, o arquivo quase não cresce
INSERT INTO bts_del SELECT g FROM generate_series(200001, 300000) g;
SELECT pg_relation_size('bts_del_k') < 600 * 8192 AS reused_deleted_pages,
       pg_size_pretty(pg_relation_size('bts_del_k')) AS size, leaf_pages, deleted_pages
FROM pgstatindex('bts_del_k');

-- @A [valor 274]  quem devolve um índice compacto é o REINDEX, que reconstrói a árvore
REINDEX INDEX bts_del_k;
SELECT leaf_pages, deleted_pages, avg_leaf_density, pg_size_pretty(index_size) AS size
FROM pgstatindex('bts_del_k');
