-- Indexação no MySQL · MySQL · 00: carga
--
-- Cria as tabelas grandes que os exemplos 01, 02 e 03 leem. Leva menos de
-- um minuto.
--
--   myidx_users           1 milhão de linhas, PK BIGINT, índices em email e created_at
--   myidx_events_bigint   500 mil linhas, PK BIGINT, três índices secundários
--   myidx_events_uuid     as mesmas 500 mil linhas, PK CHAR(36) (UUID em texto)
--
-- Os exemplos 04, 05 e 06 criam as próprias tabelas, menores.
--
-- STATS_AUTO_RECALC = 0: as estatísticas só mudam no ANALYZE TABLE daqui. Sem
-- isso o InnoDB as recalcula em segundo plano depois da carga, percorrendo
-- os índices, e esse trabalho entraria nas contagens do exemplo 02.
--
-- Rodar: tools/run src/indexing/mysql_indexing/mysql/00_setup.sql

DROP TABLE IF EXISTS myidx_users, myidx_events_bigint, myidx_events_uuid;

SET SESSION cte_max_recursion_depth = 1000000;

CREATE TABLE myidx_users (
    id          BIGINT      NOT NULL,
    email       VARCHAR(64) NOT NULL,
    created_at  DATETIME    NOT NULL,
    name        VARCHAR(64) NOT NULL,
    login_count INT         NOT NULL DEFAULT 0,
    PRIMARY KEY (id)
) ENGINE = InnoDB STATS_AUTO_RECALC = 0;

-- created_at fica espalhado ao longo de 2024, sem relação com a ordem dos ids.
INSERT INTO myidx_users (id, email, created_at, name)
WITH RECURSIVE seq (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < 1000000)
SELECT n,
       CONCAT('user', LPAD(n, 7, '0'), '@example.com'),
       TIMESTAMPADD(SECOND, (n * 7919) % 31536000, '2024-01-01 00:00:00'),
       CONCAT('User ', n)
FROM seq;

ALTER TABLE myidx_users
    ADD INDEX myidx_users_email (email),
    ADD INDEX myidx_users_created_at (created_at);

CREATE TABLE myidx_events_bigint (
    id         BIGINT      NOT NULL,
    user_id    INT         NOT NULL,
    kind       VARCHAR(20) NOT NULL,
    created_at DATETIME    NOT NULL,
    PRIMARY KEY (id)
) ENGINE = InnoDB STATS_AUTO_RECALC = 0;

CREATE TABLE myidx_events_uuid (
    id         CHAR(36)    NOT NULL,
    user_id    INT         NOT NULL,
    kind       VARCHAR(20) NOT NULL,
    created_at DATETIME    NOT NULL,
    PRIMARY KEY (id)
) ENGINE = InnoDB STATS_AUTO_RECALC = 0;

INSERT INTO myidx_events_bigint
WITH RECURSIVE seq (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM seq WHERE n < 500000)
SELECT n,
       n % 50000,
       ELT(1 + n % 4, 'login', 'logout', 'purchase', 'refund'),
       TIMESTAMPADD(MINUTE, n, '2024-01-01 00:00:00')
FROM seq;

-- As mesmas linhas, trocando o id por um UUID em texto (derivado do MD5 do
-- id, para a carga ser sempre igual). O ORDER BY insere na ordem da PK: assim
-- a diferença de tamanho medida no exemplo 03 vem só da largura da chave, não
-- de páginas divididas por inserção fora de ordem.
INSERT INTO myidx_events_uuid
SELECT CONCAT(SUBSTR(h, 1, 8), '-', SUBSTR(h, 9, 4), '-', SUBSTR(h, 13, 4), '-',
              SUBSTR(h, 17, 4), '-', SUBSTR(h, 21, 12)),
       user_id, kind, created_at
FROM (SELECT MD5(id) AS h, user_id, kind, created_at FROM myidx_events_bigint) AS src
ORDER BY h;

ALTER TABLE myidx_events_bigint
    ADD INDEX by_user (user_id), ADD INDEX by_kind (kind), ADD INDEX by_created (created_at);
ALTER TABLE myidx_events_uuid
    ADD INDEX by_user (user_id), ADD INDEX by_kind (kind), ADD INDEX by_created (created_at);

ANALYZE TABLE myidx_users, myidx_events_bigint, myidx_events_uuid;

SELECT table_name, index_name, stat_value AS pages,
       ROUND(stat_value * @@innodb_page_size / 1024 / 1024, 1) AS size_mb
FROM mysql.innodb_index_stats
WHERE database_name = DATABASE() AND table_name LIKE 'myidx\_%' AND stat_name = 'size'
ORDER BY table_name, index_name;
