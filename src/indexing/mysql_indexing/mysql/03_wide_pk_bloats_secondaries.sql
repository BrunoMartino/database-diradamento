-- Indexação no MySQL · MySQL · 03: PK larga incha todos os índices secundários
--
-- Como todo índice secundário guarda o valor da PK (exemplo 02), o tamanho
-- da PK é pago de novo em cada um deles. As duas tabelas têm as mesmas
-- 500 mil linhas e os mesmos três índices secundários; só muda a PK:
--   myidx_events_bigint   id BIGINT    (8 bytes)
--   myidx_events_uuid     id CHAR(36)  (UUID em texto, 36 bytes)
--
-- Tamanhos lidos de mysql.innodb_index_stats, atualizados pelo ANALYZE TABLE
-- do setup. Só lê. Pressupõe 00_setup.sql. Uma sessão só.
--
-- Rodar: tools/run src/indexing/mysql_indexing/mysql/03_wide_pk_bloats_secondaries.sql

-- @A [valor 500000]  mesmas linhas nas duas tabelas
SELECT (SELECT COUNT(*) FROM myidx_events_bigint) AS rows_bigint,
       (SELECT COUNT(*) FROM myidx_events_uuid)   AS rows_uuid;

-- @A [valor 36]  o que cada índice secundário carrega por entrada: 36 bytes em vez de 8
SELECT LENGTH(id) AS uuid_pk_bytes, id FROM myidx_events_uuid LIMIT 1;

-- @A [valor 3]  os três secundários das duas tabelas terminam com a PK
SELECT COUNT(*) AS secondaries_ending_with_pk
FROM mysql.innodb_index_stats
WHERE database_name = DATABASE() AND table_name = 'myidx_events_uuid'
  AND index_name <> 'PRIMARY' AND stat_description LIKE '%,id';

-- @A [linhas 4]  tamanho de cada índice, em páginas de 16 KB e em MB
SELECT b.index_name,
       b.stat_value AS pages_bigint,
       u.stat_value AS pages_uuid,
       ROUND(b.stat_value * @@innodb_page_size / 1024 / 1024, 1) AS mb_bigint,
       ROUND(u.stat_value * @@innodb_page_size / 1024 / 1024, 1) AS mb_uuid,
       ROUND(u.stat_value / b.stat_value, 2) AS times_bigger
FROM mysql.innodb_index_stats AS b
JOIN mysql.innodb_index_stats AS u
  ON u.database_name = b.database_name AND u.index_name = b.index_name AND u.stat_name = b.stat_name
WHERE b.database_name = DATABASE() AND b.stat_name = 'size'
  AND b.table_name = 'myidx_events_bigint' AND u.table_name = 'myidx_events_uuid'
ORDER BY b.index_name;

-- @A [valor > 2]  cada secundário ficou mais de 2 vezes maior, sem que a coluna indexada mudasse
SELECT MIN(ROUND(u.stat_value / b.stat_value, 2)) AS smallest_growth_among_secondaries
FROM mysql.innodb_index_stats AS b
JOIN mysql.innodb_index_stats AS u
  ON u.database_name = b.database_name AND u.index_name = b.index_name AND u.stat_name = b.stat_name
WHERE b.database_name = DATABASE() AND b.stat_name = 'size' AND b.index_name <> 'PRIMARY'
  AND b.table_name = 'myidx_events_bigint' AND u.table_name = 'myidx_events_uuid';

-- @A [valor > 2]  somando tudo: a mesma informação ocupa mais de 2 vezes o espaço
SELECT ROUND(SUM(IF(table_name = 'myidx_events_uuid', stat_value, 0))
           / SUM(IF(table_name = 'myidx_events_bigint', stat_value, 0)), 2) AS times_bigger,
       ROUND(SUM(IF(table_name = 'myidx_events_bigint', stat_value, 0)) * @@innodb_page_size / 1024 / 1024, 1) AS total_mb_bigint,
       ROUND(SUM(IF(table_name = 'myidx_events_uuid', stat_value, 0)) * @@innodb_page_size / 1024 / 1024, 1) AS total_mb_uuid
FROM mysql.innodb_index_stats
WHERE database_name = DATABASE() AND stat_name = 'size'
  AND table_name IN ('myidx_events_bigint', 'myidx_events_uuid');
