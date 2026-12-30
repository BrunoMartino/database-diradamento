-- Indexação no MySQL · MySQL · 05: o que cada escrita toca
--
-- Uma tabela InnoDB com a PK e mais 4 índices secundários. Depois de cada
-- escrita, o buffer pool mostra quais índices ficaram com página suja
-- (modificada em memória e ainda não gravada em disco):
--   UPDATE em coluna sem índice    só o PRIMARY (a linha mora nele)
--   UPDATE em coluna indexada      o PRIMARY e o índice daquela coluna
--   UPDATE da PK                   todos: cada secundário guarda o valor da PK
--   DELETE                         todos: a linha tem uma entrada em cada índice
--
-- FLUSH TABLES ... FOR EXPORT grava em disco todas as páginas sujas da
-- tabela; é o que zera a contagem antes de cada escrita.
-- Tabela própria de 50 mil linhas, recriada a cada execução. Uma sessão só.
--
-- Rodar: tools/run src/indexing/mysql_indexing/mysql/05_update_cost_by_column.sql

-- @setup
DROP TABLE IF EXISTS myidx_orders, myidx_dirty_pages;
DROP PROCEDURE IF EXISTS myidx_write;
CREATE TABLE myidx_orders (
    id          BIGINT      NOT NULL,
    customer_id INT         NOT NULL,
    status      VARCHAR(20) NOT NULL,
    total_cents INT         NOT NULL,
    created_at  DATETIME    NOT NULL,
    notes       VARCHAR(60) NOT NULL,
    PRIMARY KEY (id),
    KEY by_customer (customer_id),
    KEY by_status (status),
    KEY by_total (total_cents),
    KEY by_created (created_at)
) ENGINE = InnoDB STATS_AUTO_RECALC = 0;
SET SESSION cte_max_recursion_depth = 100000;
INSERT INTO myidx_orders
WITH RECURSIVE seq (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < 50000)
SELECT n, n % 5000, 'pending', (n * 37) % 100000,
       TIMESTAMPADD(MINUTE, n, '2024-01-01 00:00:00'), CONCAT('note ', n)
FROM seq;
CREATE TABLE myidx_dirty_pages (
    index_name  VARCHAR(64) NOT NULL,
    dirty_pages INT         NOT NULL
) ENGINE = MEMORY;

-- Executa a escrita e, na mesma chamada, anota em myidx_dirty_pages quantas
-- páginas sujas cada índice de myidx_orders tem no buffer pool. Fazer as duas
-- coisas juntas não dá tempo de o InnoDB gravar as páginas em disco no meio.
-- @setup [bloco]
CREATE PROCEDURE myidx_write(IN statement TEXT)
BEGIN
    SET @myidx_statement = statement;
    PREPARE myidx_stmt FROM @myidx_statement;
    EXECUTE myidx_stmt;
    DEALLOCATE PREPARE myidx_stmt;
    DELETE FROM myidx_dirty_pages;
    INSERT INTO myidx_dirty_pages
    SELECT INDEX_NAME, COUNT(*)
    FROM information_schema.INNODB_BUFFER_PAGE
    WHERE TABLE_NAME = CONCAT('`', DATABASE(), '`.`myidx_orders`') AND OLDEST_MODIFICATION > 0
    GROUP BY INDEX_NAME;
END

-- @A [valor 0]  depois do FLUSH não sobra página suja da tabela
FLUSH TABLES myidx_orders FOR EXPORT;
UNLOCK TABLES;
SELECT COUNT(*) AS dirty_pages FROM information_schema.INNODB_BUFFER_PAGE
WHERE TABLE_NAME = CONCAT('`', DATABASE(), '`.`myidx_orders`') AND OLDEST_MODIFICATION > 0;

-- UPDATE em coluna sem índice (notes).
-- @A
CALL myidx_write('UPDATE myidx_orders SET notes = ''changed'' WHERE id = 1000');

-- @A [valor PRIMARY]  só o índice clustered foi tocado; os 4 secundários nem ficaram sabendo
SELECT index_name, dirty_pages FROM myidx_dirty_pages ORDER BY index_name;

-- @A [valor 1]
SELECT COUNT(*) AS indexes_with_dirty_pages FROM myidx_dirty_pages;

-- O mesmo com 1.000 linhas.
-- @A
FLUSH TABLES myidx_orders FOR EXPORT;
UNLOCK TABLES;
CALL myidx_write('UPDATE myidx_orders SET notes = ''changed'' WHERE id BETWEEN 10001 AND 11000');

-- @A [valor 1]  mil linhas alteradas e só o PRIMARY com página suja
SELECT COUNT(*) AS indexes_with_dirty_pages, SUM(dirty_pages) AS dirty_pages FROM myidx_dirty_pages;

-- @A [valor 1000]  as mil linhas foram mesmo alteradas
SELECT COUNT(*) FROM myidx_orders WHERE notes = 'changed' AND id BETWEEN 10001 AND 11000;

-- UPDATE em coluna indexada (status).
-- @A
FLUSH TABLES myidx_orders FOR EXPORT;
UNLOCK TABLES;
CALL myidx_write('UPDATE myidx_orders SET status = ''paid'' WHERE id = 2000');

-- @A [linhas 2]  o PRIMARY e o índice da coluna alterada; os outros 3 secundários continuam fora
SELECT index_name, dirty_pages FROM myidx_dirty_pages ORDER BY index_name;

-- @A [valor 1]
SELECT COUNT(*) AS by_status_is_dirty FROM myidx_dirty_pages WHERE index_name = 'by_status';

-- UPDATE da PK.
-- @A
FLUSH TABLES myidx_orders FOR EXPORT;
UNLOCK TABLES;
CALL myidx_write('UPDATE myidx_orders SET id = 900000 WHERE id = 3000');

-- @A [linhas 5]  todos os índices: o valor antigo da PK sai e o novo entra em cada um
SELECT index_name, dirty_pages FROM myidx_dirty_pages ORDER BY index_name;

-- @A [valor 1]  a linha agora é achada pelo id novo
SELECT COUNT(*) FROM myidx_orders WHERE id = 900000;

-- O mesmo com 1.000 linhas.
-- @A
FLUSH TABLES myidx_orders FOR EXPORT;
UNLOCK TABLES;
CALL myidx_write('UPDATE myidx_orders SET id = id + 1000000 WHERE id BETWEEN 20001 AND 21000');

-- @A [linhas 5]  as mil linhas sujam páginas nos 5 índices
SELECT index_name, dirty_pages FROM myidx_dirty_pages ORDER BY index_name;

-- @A [valor 5]
SELECT COUNT(*) AS indexes_with_dirty_pages, SUM(dirty_pages) AS dirty_pages FROM myidx_dirty_pages;

-- DELETE.
-- @A
FLUSH TABLES myidx_orders FOR EXPORT;
UNLOCK TABLES;
CALL myidx_write('DELETE FROM myidx_orders WHERE id = 4000');

-- @A [valor 5]  a linha tinha uma entrada em cada índice, e o DELETE mexe em todas
SELECT COUNT(*) AS indexes_with_dirty_pages FROM myidx_dirty_pages;

-- @A [valor 0]
SELECT COUNT(*) FROM myidx_orders WHERE id = 4000;
