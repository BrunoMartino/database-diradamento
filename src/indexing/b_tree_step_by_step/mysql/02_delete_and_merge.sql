-- B-tree passo a passo · MySQL · 02: deleção e merge de páginas
--
-- O InnoDB faz merge de verdade. Quando a remoção deixa uma página abaixo
-- do limiar (MERGE_THRESHOLD, 50% por padrão), ele tenta juntá-la com uma
-- vizinha. A remoção física não acontece no DELETE: é a purga, em segundo
-- plano, que tira os registros e dispara os merges. Quando sobra pouco, a
-- raiz volta a ser folha e a árvore perde um nível.
--
-- O exemplo liga dois grupos de contadores de information_schema.INNODB_METRICS
-- que vêm desligados (SET GLOBAL innodb_monitor_enable) e os deixa ligados.
--
-- Rodar: tools/run src/indexing/b_tree_step_by_step/mysql/02_delete_and_merge.sql

-- @setup
SET SESSION cte_max_recursion_depth = 1000000;
SET GLOBAL innodb_monitor_enable = 'module_index';
SET GLOBAL innodb_monitor_enable = 'purge_del_mark_records';
DROP TABLE IF EXISTS bts_del;
CREATE TABLE bts_del (id BIGINT NOT NULL PRIMARY KEY, pad CHAR(20) NOT NULL) ENGINE = InnoDB;
INSERT INTO bts_del WITH RECURSIVE seq (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < 200000) SELECT n, 'xxxxxxxxxxxxxxxxxxxx' FROM seq;
CREATE OR REPLACE VIEW bts_pages AS
SELECT SUBSTRING_INDEX(t.NAME, '/', -1) AS table_name, i.NAME AS index_name, p.PAGE_NUMBER AS page_number,
       p.PAGE_NUMBER = i.PAGE_NO AS is_root, p.NUMBER_RECORDS AS records,
       ROUND(p.DATA_SIZE / NULLIF(p.NUMBER_RECORDS, 0)) AS bytes_per_record
FROM information_schema.INNODB_TABLES t
JOIN information_schema.INNODB_INDEXES i ON i.TABLE_ID = t.TABLE_ID
JOIN information_schema.INNODB_BUFFER_PAGE p ON p.SPACE = i.SPACE AND p.INDEX_NAME = i.NAME
WHERE t.NAME LIKE 'lab/bts\_%' AND p.PAGE_TYPE = 'INDEX';
DROP PROCEDURE IF EXISTS bts_wait_purge;

-- Espera a purga remover p_records registros marcados como apagados (no máximo 50 segundos).
-- @setup [bloco]
CREATE PROCEDURE bts_wait_purge(p_already_purged BIGINT, p_records BIGINT)
BEGIN
    DECLARE v_purged BIGINT DEFAULT 0;
    DECLARE v_tries  INT DEFAULT 0;
    REPEAT
        DO SLEEP(0.25);
        SELECT COUNT - p_already_purged INTO v_purged
        FROM information_schema.INNODB_METRICS WHERE NAME = 'purge_del_mark_records';
        SET v_tries = v_tries + 1;
    UNTIL v_purged >= p_records OR v_tries >= 200 END REPEAT;
    SELECT v_purged AS records_purged;
END

-- @A [valor 626]  ponto de partida: 200.000 linhas; a raiz tem um registro por folha, 626 folhas
SELECT records AS root_records, bytes_per_record FROM bts_pages WHERE table_name = 'bts_del' AND is_root;

-- @A [valor 50]  o limiar de merge do índice: página que cai abaixo de 50% de ocupação vira candidata
SELECT i.MERGE_THRESHOLD, i.NAME AS index_name
FROM information_schema.INNODB_INDEXES i
JOIN information_schema.INNODB_TABLES t ON t.TABLE_ID = i.TABLE_ID
WHERE t.NAME = 'lab/bts_del';

-- @A [valor 40]  primeiro, uma folha só: as linhas 95861 a 96140 são 280 das 320 linhas de uma mesma folha, que fica com 40 (12%)
SELECT COUNT INTO @merges FROM information_schema.INNODB_METRICS WHERE NAME = 'index_page_merge_successful';
SELECT COUNT INTO @attempts FROM information_schema.INNODB_METRICS WHERE NAME = 'index_page_merge_attempts';
SELECT COUNT INTO @purged FROM information_schema.INNODB_METRICS WHERE NAME = 'purge_del_mark_records';
DELETE FROM bts_del WHERE id BETWEEN 95861 AND 96140;
CALL bts_wait_purge(@purged, 280);
SELECT MIN(records) AS rows_in_emptiest_leaf, SUM(records = 320) AS full_leaves, COUNT(*) AS leaf_pages
FROM bts_pages WHERE table_name = 'bts_del' AND NOT is_root;

-- @A [valor > 0]  o InnoDB tentou o merge: a folha está abaixo do limiar
SELECT COUNT - @attempts AS merge_attempts FROM information_schema.INNODB_METRICS WHERE NAME = 'index_page_merge_attempts';

-- @A [valor 0]  mas as duas vizinhas estão cheias (320 linhas) e 40 + 320 não cabem numa página: nenhum merge. E ele não pega linhas emprestadas: a folha fica com 40
-- A prova é a contagem de folhas desta tabela, que continua em 626. O contador
-- index_page_merge_successful é do servidor inteiro e pode incluir a purga de
-- outras tabelas, por isso aqui ele não serve para afirmar "zero".
SELECT 626 - COUNT(*) AS leaves_merged FROM bts_pages WHERE table_name = 'bts_del' AND NOT is_root;

-- @A [linhas 79888]  agora 4 de cada 10 linhas da tabela inteira, espalhadas: cada folha cai de 94% para perto de 56%, ainda acima do limiar
SELECT COUNT INTO @merges FROM information_schema.INNODB_METRICS WHERE NAME = 'index_page_merge_successful';
SELECT COUNT INTO @purged FROM information_schema.INNODB_METRICS WHERE NAME = 'purge_del_mark_records';
DELETE FROM bts_del WHERE id % 10 BETWEEN 1 AND 4;

-- @A [valor >= 79888]  o DELETE só marca os registros; quem remove é a purga, em segundo plano, depois do COMMIT
CALL bts_wait_purge(@purged, 79888);

-- @A [valor < 10]  acima do limiar quase não há merge (só nas pontas, onde a página já estava pela metade)
SELECT COUNT - @merges AS page_merges FROM information_schema.INNODB_METRICS WHERE NAME = 'index_page_merge_successful';

-- @A [valor > 600]  a raiz continua com um registro por folha: as folhas ficaram, só mais vazias
SELECT records AS root_records, ROUND(119832 / records) AS avg_rows_per_leaf
FROM bts_pages WHERE table_name = 'bts_del' AND is_root;

-- @A [linhas 99860]  apaga mais 5 de cada 10: agora cada folha fica com 10% do que tinha, bem abaixo do limiar
SELECT COUNT INTO @merges FROM information_schema.INNODB_METRICS WHERE NAME = 'index_page_merge_successful';
SELECT COUNT INTO @purged FROM information_schema.INNODB_METRICS WHERE NAME = 'purge_del_mark_records';
DELETE FROM bts_del WHERE id % 10 BETWEEN 5 AND 9;

-- @A [valor >= 99860]
CALL bts_wait_purge(@purged, 99860);

-- @A [valor > 500]  merges de página bem-sucedidos durante a purga
SELECT COUNT - @merges AS page_merges FROM information_schema.INNODB_METRICS WHERE NAME = 'index_page_merge_successful';

-- @A [valor < 200]  a raiz perdeu os ponteiros das páginas absorvidas: de 626 folhas para menos de 100
SELECT records AS root_records, bytes_per_record FROM bts_pages WHERE table_name = 'bts_del' AND is_root;

-- @A [valor > 160]  as 19.972 linhas que sobraram voltaram a ocupar mais da metade de cada folha (a folha cheia tinha 320)
SELECT ROUND(19972 / records) AS avg_rows_per_leaf, records AS leaf_pages
FROM bts_pages WHERE table_name = 'bts_del' AND is_root;

-- @A [linhas 19871]  apaga quase tudo: sobram as 101 últimas linhas
SELECT COUNT INTO @purged FROM information_schema.INNODB_METRICS WHERE NAME = 'purge_del_mark_records';
DELETE FROM bts_del WHERE id < 199000;

-- @A [valor >= 19871]
CALL bts_wait_purge(@purged, 19871);

-- @A [valor 47]  a raiz voltou a guardar linhas (47 bytes por registro): é folha outra vez. A árvore perdeu um nível
SELECT bytes_per_record, records AS root_records FROM bts_pages WHERE table_name = 'bts_del' AND is_root;

-- @A [valor 101]
SELECT COUNT(*) FROM bts_del;

-- @A [valor > 5]  o arquivo da tabela não encolheu: as páginas liberadas ficam dentro dele, para reuso
SELECT ROUND(FILE_SIZE / 1024 / 1024) AS file_mb FROM information_schema.INNODB_TABLESPACES WHERE NAME = 'lab/bts_del';

-- @A  quem devolve o espaço é a reconstrução da tabela
OPTIMIZE TABLE bts_del;

-- @A [valor < 1]
SELECT ROUND(FILE_SIZE / 1024 / 1024) AS file_mb FROM information_schema.INNODB_TABLESPACES WHERE NAME = 'lab/bts_del';
