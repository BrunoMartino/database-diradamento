-- B-tree passo a passo · MySQL · 01: split, promoção e nível novo
--
-- O InnoDB não mostra por SQL o nível de cada página, mas mostra a página
-- raiz: quantos registros ela tem e quantos bytes cada um ocupa. Enquanto a
-- tabela cabe numa página, a raiz guarda linhas (47 bytes cada). Quando ela
-- enche (na 321ª linha), o conteúdo desce para páginas novas e a raiz passa a guardar um
-- registro de 17 bytes por página filha. A raiz nunca muda de endereço.
--
-- Rodar: tools/run src/indexing/b_tree_step_by_step/mysql/01_split_and_new_level.sql

-- @setup
SET SESSION cte_max_recursion_depth = 1000000;
DROP TABLE IF EXISTS bts_seq, bts_grow, bts_grow_random;
CREATE TABLE bts_seq (n BIGINT NOT NULL PRIMARY KEY) ENGINE = InnoDB;
INSERT INTO bts_seq WITH RECURSIVE seq (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < 300000) SELECT n FROM seq;
CREATE TABLE bts_grow (id BIGINT NOT NULL PRIMARY KEY, pad CHAR(20) NOT NULL) ENGINE = InnoDB;
CREATE TABLE bts_grow_random (id BIGINT NOT NULL PRIMARY KEY, pad CHAR(20) NOT NULL) ENGINE = InnoDB;
-- Páginas de índice que estão na memória, com a página raiz de cada índice marcada (tabelas bts_*).
CREATE OR REPLACE VIEW bts_pages AS
SELECT SUBSTRING_INDEX(t.NAME, '/', -1) AS table_name, i.NAME AS index_name, p.PAGE_NUMBER AS page_number,
       p.PAGE_NUMBER = i.PAGE_NO AS is_root, p.NUMBER_RECORDS AS records,
       ROUND(p.DATA_SIZE / NULLIF(p.NUMBER_RECORDS, 0)) AS bytes_per_record
FROM information_schema.INNODB_TABLES t
JOIN information_schema.INNODB_INDEXES i ON i.TABLE_ID = t.TABLE_ID
JOIN information_schema.INNODB_BUFFER_PAGE p ON p.SPACE = i.SPACE AND p.INDEX_NAME = i.NAME
WHERE t.NAME LIKE 'lab/bts\_%' AND p.PAGE_TYPE = 'INDEX';

-- @A [valor 0]  tabela vazia: a raiz já existe (página 4 do arquivo da tabela) e não tem registros
SELECT records AS root_records, bytes_per_record, page_number AS root_page
FROM bts_pages WHERE table_name = 'bts_grow' AND is_root;

-- @A [valor 320]  320 linhas: cabem todas na raiz, que por enquanto é também a única folha (47 bytes por linha)
INSERT INTO bts_grow SELECT n, 'xxxxxxxxxxxxxxxxxxxx' FROM bts_seq WHERE n <= 320 ORDER BY n;
SELECT records AS root_records, bytes_per_record, page_number AS root_page
FROM bts_pages WHERE table_name = 'bts_grow' AND is_root;

-- @A [valor 2]  a 321ª linha não cabe: a raiz passa a ter 2 registros de 17 bytes, um por página filha
INSERT INTO bts_grow VALUES (321, 'xxxxxxxxxxxxxxxxxxxx');
SELECT records AS root_records, bytes_per_record, page_number AS root_page
FROM bts_pages WHERE table_name = 'bts_grow' AND is_root;

-- @A [linhas 3]  as três páginas: a raiz no mesmo endereço e duas folhas novas, com as 321 linhas divididas ao meio
SELECT page_number, is_root, records, bytes_per_record
FROM bts_pages WHERE table_name = 'bts_grow' AND records > 0
ORDER BY is_root DESC, page_number;

-- @A [valor > 600]  200.000 linhas: a raiz tem um registro por folha. Dois níveis
INSERT INTO bts_grow SELECT n, 'xxxxxxxxxxxxxxxxxxxx' FROM bts_seq WHERE n BETWEEN 322 AND 200000 ORDER BY n;
SELECT records AS root_records, bytes_per_record FROM bts_pages WHERE table_name = 'bts_grow' AND is_root;

-- @A [valor 320]  inserção em ordem crescente: as folhas seguintes enchem até 320 linhas (15.040 bytes de dados numa página de 16.384)
SELECT MAX(records) AS rows_in_fullest_leaf, MIN(records) AS rows_in_emptiest_leaf, COUNT(*) AS leaf_pages
FROM bts_pages WHERE table_name = 'bts_grow' AND NOT is_root;

-- @A [valor > 900]  290.000 linhas: a raiz quase cheia (cabem 928 registros de 17 bytes)
INSERT INTO bts_grow SELECT n, 'xxxxxxxxxxxxxxxxxxxx' FROM bts_seq WHERE n BETWEEN 200001 AND 290000 ORDER BY n;
SELECT records AS root_records, bytes_per_record FROM bts_pages WHERE table_name = 'bts_grow' AND is_root;

-- @A [valor 2]  300.000 linhas: a raiz encheu e se dividiu. Voltou a ter 2 registros: a árvore ganhou o terceiro nível
INSERT INTO bts_grow SELECT n, 'xxxxxxxxxxxxxxxxxxxx' FROM bts_seq WHERE n BETWEEN 290001 AND 300000 ORDER BY n;
SELECT records AS root_records, bytes_per_record FROM bts_pages WHERE table_name = 'bts_grow' AND is_root;

-- @A [valor 2]  abaixo da raiz, 2 páginas internas (registros de 17 bytes) que dividem entre si os ponteiros para as folhas
SELECT COUNT(*) AS internal_pages_below_root, SUM(records) AS leaf_pointers, MIN(records) AS min_records, MAX(records) AS max_records
FROM bts_pages
WHERE table_name = 'bts_grow' AND NOT is_root AND bytes_per_record = 17;

-- @A [valor 200000]  as mesmas 200.000 chaves em ordem aleatória, em outra tabela
INSERT INTO bts_grow_random SELECT n, 'xxxxxxxxxxxxxxxxxxxx' FROM bts_seq WHERE n <= 200000 ORDER BY RAND(42);
SELECT COUNT(*) FROM bts_grow_random;

-- @A [valor > 700]  ordem aleatória: mais folhas, menos cheias (em ordem crescente, 200.000 linhas ocuparam 626 folhas)
SELECT COUNT(*) AS leaf_pages, ROUND(AVG(records)) AS avg_rows_per_leaf, MIN(records) AS rows_in_emptiest_leaf, MAX(records) AS rows_in_fullest_leaf
FROM bts_pages WHERE table_name = 'bts_grow_random' AND NOT is_root AND bytes_per_record = 47;
