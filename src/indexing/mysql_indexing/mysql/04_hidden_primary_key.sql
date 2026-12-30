-- Indexação no MySQL · MySQL · 04: sem PK definida, o InnoDB cria uma escondida
--
-- Toda tabela InnoDB precisa de um índice clustered. A escolha, medida aqui:
--   1. a PRIMARY KEY, se existir;
--   2. senão, o primeiro índice UNIQUE com todas as colunas NOT NULL;
--   3. senão, um índice escondido, GEN_CLUST_INDEX, sobre uma coluna interna
--      (DB_ROW_ID) que nenhum SELECT enxerga.
-- Em qualquer dos casos, os índices secundários guardam essa chave.
--
-- Também mostra as duas variáveis do MySQL 8 que evitam a tabela sem PK:
-- sql_generate_invisible_primary_key e sql_require_primary_key (as duas
-- desligadas por padrão).
--
-- Tabelas próprias, recriadas a cada execução. Uma sessão só.
--
-- Rodar: tools/run src/indexing/mysql_indexing/mysql/04_hidden_primary_key.sql

-- @setup
DROP TABLE IF EXISTS myidx_no_pk, myidx_unique_not_null, myidx_invisible_pk, myidx_required_pk;
CREATE TABLE myidx_no_pk (
    email VARCHAR(64) NOT NULL,
    city  VARCHAR(40) NULL,
    KEY by_email (email)
) ENGINE = InnoDB;
INSERT INTO myidx_no_pk VALUES ('ana@example.com', 'Recife'), ('bia@example.com', 'Lisboa'), ('caio@example.com', 'Porto');
ANALYZE TABLE myidx_no_pk;

-- @A [linhas 1]  SHOW INDEX só conhece o índice que foi criado
SHOW INDEX FROM myidx_no_pk;

-- @A [valor GEN_CLUST_INDEX]  o InnoDB tem dois: o clustered escondido (TYPE 1) e o secundário
SELECT i.NAME, i.TYPE, i.N_FIELDS
FROM information_schema.INNODB_INDEXES AS i
JOIN information_schema.INNODB_TABLES AS t USING (TABLE_ID)
WHERE t.NAME = CONCAT(DATABASE(), '/myidx_no_pk')
ORDER BY i.INDEX_ID;

-- @A [linhas 3]  a chave escondida se chama DB_ROW_ID, e o secundário termina com ela
SELECT index_name, stat_name, stat_description
FROM mysql.innodb_index_stats
WHERE database_name = DATABASE() AND table_name = 'myidx_no_pk' AND stat_name LIKE 'n_diff%'
ORDER BY index_name, stat_name;

-- @A [valor 1]
SELECT COUNT(*) AS secondary_ends_with_hidden_key
FROM mysql.innodb_index_stats
WHERE database_name = DATABASE() AND table_name = 'myidx_no_pk'
  AND index_name = 'by_email' AND stat_description = 'email,DB_ROW_ID';

-- @A [erro 1054]  a coluna existe só dentro do InnoDB: o SQL não a enxerga
SELECT DB_ROW_ID FROM myidx_no_pk;

-- Com um índice UNIQUE em coluna NOT NULL, ele vira o clustered.
-- @setup
CREATE TABLE myidx_unique_not_null (
    email VARCHAR(64) NOT NULL,
    city  VARCHAR(40) NULL,
    UNIQUE KEY by_email (email),
    KEY by_city (city)
) ENGINE = InnoDB;
INSERT INTO myidx_unique_not_null VALUES ('ana@example.com', 'Recife'), ('bia@example.com', 'Lisboa'), ('caio@example.com', 'Porto');
ANALYZE TABLE myidx_unique_not_null;

-- @A [valor 3]  by_email é do tipo 3 (clustered): a tabela está organizada por email
SELECT i.TYPE, i.NAME
FROM information_schema.INNODB_INDEXES AS i
JOIN information_schema.INNODB_TABLES AS t USING (TABLE_ID)
WHERE t.NAME = CONCAT(DATABASE(), '/myidx_unique_not_null')
ORDER BY i.INDEX_ID;

-- @A [valor 1]  e o outro índice guarda (city, email)
SELECT COUNT(*) AS secondary_ends_with_email
FROM mysql.innodb_index_stats
WHERE database_name = DATABASE() AND table_name = 'myidx_unique_not_null'
  AND index_name = 'by_city' AND stat_description = 'city,email';

-- sql_generate_invisible_primary_key: o MySQL acrescenta uma PK de verdade,
-- invisível para SELECT *, em toda tabela criada sem PK.
-- @A [valor 0]  desligada por padrão
SELECT @@sql_generate_invisible_primary_key AS generate_invisible_pk, @@sql_require_primary_key AS require_pk;

-- @A
SET SESSION sql_generate_invisible_primary_key = ON;
CREATE TABLE myidx_invisible_pk (
    email VARCHAR(64) NOT NULL,
    city  VARCHAR(40) NULL,
    KEY by_email (email)
) ENGINE = InnoDB;
SET SESSION sql_generate_invisible_primary_key = OFF;
INSERT INTO myidx_invisible_pk VALUES ('ana@example.com', 'Recife'), ('bia@example.com', 'Lisboa');
ANALYZE TABLE myidx_invisible_pk;

-- @A [valor PRIMARY]  agora o clustered é uma PRIMARY KEY comum, sobre a coluna my_row_id
SELECT i.NAME, i.TYPE
FROM information_schema.INNODB_INDEXES AS i
JOIN information_schema.INNODB_TABLES AS t USING (TABLE_ID)
WHERE t.NAME = CONCAT(DATABASE(), '/myidx_invisible_pk')
ORDER BY i.INDEX_ID;

-- @A [valor ana@example.com]  SELECT * não mostra my_row_id...
SELECT * FROM myidx_invisible_pk ORDER BY email;

-- @A [valor 1]  ...mas ela pode ser pedida pelo nome
SELECT my_row_id, email FROM myidx_invisible_pk ORDER BY my_row_id;

-- sql_require_primary_key: recusa a criação de tabela sem PK.
-- @A [erro 3750]
SET SESSION sql_require_primary_key = ON;
CREATE TABLE myidx_required_pk (email VARCHAR(64) NOT NULL) ENGINE = InnoDB;

-- @A
SET SESSION sql_require_primary_key = OFF;
