-- Indexação no MySQL · MySQL · 06: MyISAM, a engine em que o índice não carrega a PK
--
-- O MySQL deixa escolher a engine por tabela. MyISAM ainda existe na 8.4 e
-- guarda os dados num arquivo e todos os índices em outro: a PK é só mais
-- um índice, e nenhum índice secundário carrega o valor dela. O que dá para
-- observar por SQL, comparando com InnoDB nas mesmas 100 mil linhas:
--   - só com a PK, MyISAM já tem INDEX_LENGTH > 0 (a PK é um índice à parte);
--     InnoDB tem INDEX_LENGTH = 0 (a PK é a tabela);
--   - o mesmo índice secundário tem o mesmo tamanho com PK BIGINT e com PK
--     CHAR(36) no MyISAM; no InnoDB, a PK larga o deixa mais de 2 vezes maior;
--   - "SELECT id ... WHERE user_id = ?" resolve dentro do secundário no
--     InnoDB (Using index) e não resolve no MyISAM: lá o índice não tem o id.
--
-- Tabelas próprias, recriadas a cada execução. Uma sessão só.
--
-- Rodar: tools/run src/indexing/mysql_indexing/mysql/06_myisam_points_to_row.sql

-- @setup
DROP TABLE IF EXISTS myidx_isam_bigint, myidx_isam_uuid, myidx_inno_bigint, myidx_inno_uuid;
CREATE TABLE myidx_isam_bigint (
    id BIGINT NOT NULL, user_id INT NOT NULL, kind VARCHAR(20) NOT NULL, PRIMARY KEY (id)
) ENGINE = MyISAM;
CREATE TABLE myidx_isam_uuid (
    id CHAR(36) NOT NULL, user_id INT NOT NULL, kind VARCHAR(20) NOT NULL, PRIMARY KEY (id)
) ENGINE = MyISAM;
CREATE TABLE myidx_inno_bigint (
    id BIGINT NOT NULL, user_id INT NOT NULL, kind VARCHAR(20) NOT NULL, PRIMARY KEY (id)
) ENGINE = InnoDB;
CREATE TABLE myidx_inno_uuid (
    id CHAR(36) NOT NULL, user_id INT NOT NULL, kind VARCHAR(20) NOT NULL, PRIMARY KEY (id)
) ENGINE = InnoDB;
SET SESSION cte_max_recursion_depth = 100000;
INSERT INTO myidx_isam_bigint
WITH RECURSIVE seq (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < 100000)
SELECT n, n % 10000, ELT(1 + n % 4, 'login', 'logout', 'purchase', 'refund') FROM seq;
INSERT INTO myidx_isam_uuid
SELECT CONCAT(SUBSTR(h, 1, 8), '-', SUBSTR(h, 9, 4), '-', SUBSTR(h, 13, 4), '-', SUBSTR(h, 17, 4), '-', SUBSTR(h, 21, 12)),
       user_id, kind
FROM (SELECT MD5(id) AS h, user_id, kind FROM myidx_isam_bigint) AS src
ORDER BY h;
INSERT INTO myidx_inno_bigint SELECT * FROM myidx_isam_bigint ORDER BY id;
INSERT INTO myidx_inno_uuid SELECT * FROM myidx_isam_uuid ORDER BY id;
ANALYZE TABLE myidx_isam_bigint, myidx_isam_uuid, myidx_inno_bigint, myidx_inno_uuid;
DROP VIEW IF EXISTS myidx_engine_sizes;
CREATE VIEW myidx_engine_sizes AS
SELECT TABLE_NAME AS table_name, ENGINE AS engine, DATA_LENGTH AS data_length, INDEX_LENGTH AS index_length
FROM information_schema.TABLES
WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME IN ('myidx_isam_bigint', 'myidx_isam_uuid', 'myidx_inno_bigint', 'myidx_inno_uuid');

-- @A [valor YES]  a engine existe na 8.4
SELECT SUPPORT, ENGINE FROM information_schema.ENGINES WHERE ENGINE = 'MyISAM';

-- @A [valor InnoDB]  o padrão é InnoDB
SELECT ENGINE, SUPPORT FROM information_schema.ENGINES WHERE SUPPORT = 'DEFAULT';

-- information_schema.TABLES guarda os tamanhos em cache por um dia; zerar o
-- prazo faz a consulta ler o valor atual.
-- @A [linhas 4]  só com a PK: no MyISAM ela já ocupa INDEX_LENGTH; no InnoDB, não
SET SESSION information_schema_stats_expiry = 0;
SELECT * FROM myidx_engine_sizes ORDER BY table_name;

-- @A [valor 0]  InnoDB: nenhum índice fora da tabela
SELECT SUM(index_length) AS innodb_index_bytes FROM myidx_engine_sizes WHERE engine = 'InnoDB';

-- @A [valor > 0]  MyISAM: a PK é um índice separado do arquivo de dados
SELECT MIN(index_length) AS myisam_smallest_index_bytes FROM myidx_engine_sizes WHERE engine = 'MyISAM';

-- @A [valor 0]  e o InnoDB não tem nenhum índice clustered para as tabelas MyISAM
SELECT COUNT(*) AS innodb_indexes_of_myisam_tables
FROM information_schema.INNODB_INDEXES AS i
JOIN information_schema.INNODB_TABLES AS t USING (TABLE_ID)
WHERE t.NAME LIKE CONCAT(DATABASE(), '/myidx\\_isam\\_%');

-- Guarda os tamanhos e cria o mesmo índice secundário nas quatro tabelas.
-- @A
SELECT index_length INTO @isam_bigint_before FROM myidx_engine_sizes WHERE table_name = 'myidx_isam_bigint';
SELECT index_length INTO @isam_uuid_before   FROM myidx_engine_sizes WHERE table_name = 'myidx_isam_uuid';
ALTER TABLE myidx_isam_bigint ADD KEY by_user (user_id);
ALTER TABLE myidx_isam_uuid   ADD KEY by_user (user_id);
ALTER TABLE myidx_inno_bigint ADD KEY by_user (user_id);
ALTER TABLE myidx_inno_uuid   ADD KEY by_user (user_id);
ANALYZE TABLE myidx_isam_bigint, myidx_isam_uuid, myidx_inno_bigint, myidx_inno_uuid;

-- @A [valor 1]  MyISAM: by_user tem o mesmo tamanho com PK de 8 bytes e com PK de 36
SELECT (b.index_length - @isam_bigint_before) = (u.index_length - @isam_uuid_before) AS same_size,
       b.index_length - @isam_bigint_before AS by_user_bytes_pk_bigint,
       u.index_length - @isam_uuid_before   AS by_user_bytes_pk_uuid
FROM myidx_engine_sizes AS b, myidx_engine_sizes AS u
WHERE b.table_name = 'myidx_isam_bigint' AND u.table_name = 'myidx_isam_uuid';

-- @A [valor > 2]  InnoDB: o mesmo by_user fica mais de 2 vezes maior com a PK larga
SELECT ROUND(u.index_length / b.index_length, 2) AS times_bigger,
       b.index_length AS by_user_bytes_pk_bigint,
       u.index_length AS by_user_bytes_pk_uuid
FROM myidx_engine_sizes AS b, myidx_engine_sizes AS u
WHERE b.table_name = 'myidx_inno_bigint' AND u.table_name = 'myidx_inno_uuid';

-- A consulta que pede a PK filtrando pela coluna indexada.
-- @A [linhas 1]  InnoDB: Using index
EXPLAIN SELECT id FROM myidx_inno_bigint WHERE user_id = 42;

-- @A [valor true]
EXPLAIN FORMAT=JSON INTO @plan SELECT id FROM myidx_inno_bigint WHERE user_id = 42;
SELECT JSON_EXTRACT(@plan, '$.query_block.table.using_index') AS using_index;

-- @A [linhas 1]  MyISAM: mesmo índice, Extra vazio
EXPLAIN SELECT id FROM myidx_isam_bigint WHERE user_id = 42;

-- @A [valor NULL]  o índice não tem o id: precisa ir até a linha
EXPLAIN FORMAT=JSON INTO @plan SELECT id FROM myidx_isam_bigint WHERE user_id = 42;
SELECT JSON_EXTRACT(@plan, '$.query_block.table.using_index') AS using_index;

-- @A [valor true]  pedindo só a coluna indexada, o MyISAM também resolve dentro do índice
EXPLAIN FORMAT=JSON INTO @plan SELECT user_id FROM myidx_isam_bigint WHERE user_id = 42;
SELECT JSON_EXTRACT(@plan, '$.query_block.table.using_index') AS using_index;
