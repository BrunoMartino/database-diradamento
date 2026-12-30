-- B-tree vs. B+ tree · MySQL · 00: carga dos dados
--
-- Cria as tabelas que os exemplos 01 a 04 pressupõem. São 12 milhões de
-- linhas: levou de 2 a 3 minutos com a máquina carregada.
--
--   bpt_1m    1 milhão de linhas, PK em id e índice secundário em k
--   bpt_10m   10 milhões de linhas, só a PK
--   bpt_keys  1 milhão de linhas, a mesma chave em três larguras
--
-- Rodar: tools/run src/indexing/b_tree_vs_b_plus_tree/mysql/00_setup.sql

SET SESSION cte_max_recursion_depth = 1000000;

DROP TABLE IF EXISTS bpt_1m, bpt_10m, bpt_keys;

CREATE TABLE bpt_1m (
    id  BIGINT   NOT NULL PRIMARY KEY,
    k   BIGINT   NOT NULL,
    pad CHAR(20) NOT NULL,
    KEY bpt_1m_k (k)
) ENGINE = InnoDB;
INSERT INTO bpt_1m
WITH RECURSIVE seq (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < 1000000)
SELECT n, n, 'xxxxxxxxxxxxxxxxxxxx' FROM seq;

-- 10 milhões: dez cópias deslocadas do primeiro milhão, em ordem crescente de id.
CREATE TABLE bpt_10m (
    id BIGINT NOT NULL PRIMARY KEY,
    k  BIGINT NOT NULL
) ENGINE = InnoDB;
INSERT INTO bpt_10m SELECT id,           k FROM bpt_1m ORDER BY id;
INSERT INTO bpt_10m SELECT id + 1000000, k FROM bpt_1m ORDER BY id;
INSERT INTO bpt_10m SELECT id + 2000000, k FROM bpt_1m ORDER BY id;
INSERT INTO bpt_10m SELECT id + 3000000, k FROM bpt_1m ORDER BY id;
INSERT INTO bpt_10m SELECT id + 4000000, k FROM bpt_1m ORDER BY id;
INSERT INTO bpt_10m SELECT id + 5000000, k FROM bpt_1m ORDER BY id;
INSERT INTO bpt_10m SELECT id + 6000000, k FROM bpt_1m ORDER BY id;
INSERT INTO bpt_10m SELECT id + 7000000, k FROM bpt_1m ORDER BY id;
INSERT INTO bpt_10m SELECT id + 8000000, k FROM bpt_1m ORDER BY id;
INSERT INTO bpt_10m SELECT id + 9000000, k FROM bpt_1m ORDER BY id;

-- A mesma chave em três larguras: 8 bytes, 36 caracteres e 192 caracteres.
CREATE TABLE bpt_keys (
    id       BIGINT NOT NULL PRIMARY KEY,
    k_bigint BIGINT NOT NULL,
    k_uuid   CHAR(36)     CHARACTER SET ascii NOT NULL,
    k_long   VARCHAR(192) CHARACTER SET ascii NOT NULL
) ENGINE = InnoDB;
INSERT INTO bpt_keys
SELECT id, id,
       CONCAT_WS('-', SUBSTR(MD5(id), 1, 8), SUBSTR(MD5(id), 9, 4), SUBSTR(MD5(id), 13, 4),
                      SUBSTR(MD5(id), 17, 4), SUBSTR(MD5(id), 21, 12)),
       REPEAT(MD5(id), 6)
FROM bpt_1m ORDER BY id;
CREATE INDEX bpt_keys_bigint ON bpt_keys (k_bigint);
CREATE INDEX bpt_keys_uuid   ON bpt_keys (k_uuid);
CREATE INDEX bpt_keys_long   ON bpt_keys (k_long);

-- Atualiza mysql.innodb_index_stats, de onde os exemplos leem tamanho e folhas.
ANALYZE TABLE bpt_1m, bpt_10m, bpt_keys;

-- O InnoDB não mostra por SQL o nível de cada página. O que ele mostra, em
-- INNODB_BUFFER_PAGE, é quantos registros e quantos bytes de dados tem cada
-- página que está na memória. Esta view junta isso com a página raiz de cada
-- índice (INNODB_INDEXES.PAGE_NO) para as tabelas bpt_*.
CREATE OR REPLACE VIEW bpt_pages AS
SELECT SUBSTRING_INDEX(t.NAME, '/', -1)          AS table_name,
       i.NAME                                    AS index_name,
       p.PAGE_NUMBER                             AS page_number,
       p.PAGE_NUMBER = i.PAGE_NO                 AS is_root,
       p.NUMBER_RECORDS                          AS records,
       ROUND(p.DATA_SIZE / p.NUMBER_RECORDS)     AS bytes_per_record
FROM information_schema.INNODB_TABLES t
JOIN information_schema.INNODB_INDEXES i ON i.TABLE_ID = t.TABLE_ID
JOIN information_schema.INNODB_BUFFER_PAGE p ON p.SPACE = i.SPACE AND p.INDEX_NAME = i.NAME
WHERE t.NAME LIKE 'lab/bpt\_%' AND p.PAGE_TYPE = 'INDEX' AND p.NUMBER_RECORDS > 0;

-- Grava em disco todas as páginas de bpt_1m: o script _ibd_pages.py lê o arquivo
-- da tabela direto, e página que ainda está só na memória não apareceria nele.
FLUSH TABLES bpt_1m FOR EXPORT;
UNLOCK TABLES;

SELECT table_name, index_name, stat_value AS pages,
       CONCAT(ROUND(stat_value * @@innodb_page_size / 1024 / 1024), ' MB') AS size
FROM mysql.innodb_index_stats
WHERE database_name = 'lab' AND table_name LIKE 'bpt\_%' AND stat_name = 'size'
ORDER BY table_name, index_name;
