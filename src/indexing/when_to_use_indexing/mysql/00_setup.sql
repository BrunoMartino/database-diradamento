-- Quando usar índice · MySQL · 00: carga das tabelas dos exemplos 01 e 02
--
-- wi_t          1.000.000 de linhas, colunas f1 e f2, um índice em cada uma.
--               f1: o valor 0 ocupa 75% da tabela; 1 a 5 ocupam 5% cada; 99 aparece em 3 linhas.
--               f2: 20 valores, 5% cada, independentes de f1.
-- wi_customers  1.000.000 de clientes com índice em state:
--               999.996 na Califórnia (CA), 3 no Texas (TX), 1 na Flórida (FL).
--
-- Os valores saem de fórmulas sobre o id, para os três bancos terem as mesmas contagens.
--
-- Rodar: tools/run src/indexing/when_to_use_indexing/mysql/00_setup.sql

source src/indexing/when_to_use_indexing/mysql/_helpers.sql

SET SESSION cte_max_recursion_depth = 1000000;

DROP TABLE IF EXISTS wi_t;
CREATE TABLE wi_t (
    id      INT PRIMARY KEY,
    f1      INT NOT NULL,
    f2      INT NOT NULL,
    payload VARCHAR(80) NOT NULL
) ENGINE = InnoDB;
INSERT INTO wi_t
WITH RECURSIVE seq (g) AS (SELECT 1 UNION ALL SELECT g + 1 FROM seq WHERE g < 1000000)
SELECT g,
       CASE WHEN g IN (250000, 500000, 750000) THEN 99
            WHEN g % 4 < 3 THEN 0
            ELSE (g DIV 4) % 5 + 1 END,
       (g DIV 20) % 20,
       REPEAT('x', 60)
FROM seq;
ALTER TABLE wi_t ADD INDEX wi_t_f1_idx (f1), ADD INDEX wi_t_f2_idx (f2);

DROP TABLE IF EXISTS wi_customers;
CREATE TABLE wi_customers (
    id    INT PRIMARY KEY,
    name  VARCHAR(40) NOT NULL,
    state CHAR(2) NOT NULL
) ENGINE = InnoDB;
INSERT INTO wi_customers
WITH RECURSIVE seq (g) AS (SELECT 1 UNION ALL SELECT g + 1 FROM seq WHERE g < 1000000)
SELECT g,
       CONCAT('customer ', g),
       CASE WHEN g IN (250000, 500000, 750000) THEN 'TX'
            WHEN g = 999999 THEN 'FL'
            ELSE 'CA' END
FROM seq;
ALTER TABLE wi_customers ADD INDEX wi_customers_state_idx (state);

-- ANALYZE TABLE recalcula as estatísticas persistentes do InnoDB.
ANALYZE TABLE wi_t, wi_customers;

SELECT '== distribuição de f1 em wi_t ==' AS '';
SELECT f1, COUNT(*) AS `rows`, ROUND(100 * COUNT(*) / SUM(COUNT(*)) OVER (), 2) AS pct
FROM wi_t GROUP BY f1 ORDER BY f1;

CALL wi_check((SELECT COUNT(*) FROM wi_t WHERE f1 = 1 AND f2 = 4) = 2500,
              'f1 = 1 (50.000 linhas) e f2 = 4 (50.000 linhas) juntos sobram 2.500');
CALL wi_check((SELECT COUNT(*) FROM wi_customers WHERE state <> 'CA') = 4,
              'wi_customers: 999.996 em CA, 3 em TX, 1 em FL');
