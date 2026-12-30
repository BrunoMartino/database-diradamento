-- Índices parciais · MySQL · 00: carga
--
-- Cria pi_orders com 1.000.000 de pedidos. Os 10.000 mais recentes (1%)
-- estão 'active'; os outros 990.000 estão 'completed'. É a tabela que o
-- exemplo 02 pressupõe. Os valores saem de fórmulas sobre o id, para
-- PostgreSQL, MySQL e MongoDB terem exatamente as mesmas linhas.
--
-- Rodar: tools/run src/indexing/partial_indexes/mysql/00_setup.sql

source src/indexing/partial_indexes/mysql/_helpers.sql

DROP TABLE IF EXISTS pi_orders;
CREATE TABLE pi_orders (
    id          INT           PRIMARY KEY,
    customer_id INT           NOT NULL,
    status      VARCHAR(20)   NOT NULL,
    total       DECIMAL(10,2) NOT NULL,
    created_at  DATETIME      NOT NULL
) ENGINE = InnoDB;

-- A CTE recursiva gera os ids de 1 a 1.000.000.
SET SESSION cte_max_recursion_depth = 1000000;
INSERT INTO pi_orders
WITH RECURSIVE seq (g) AS (SELECT 1 UNION ALL SELECT g + 1 FROM seq WHERE g < 1000000)
SELECT g,
       (g * 7919) % 20000 + 1,                               -- 20.000 clientes, 50 pedidos cada
       IF(g > 990000, 'active', 'completed'),
       ((g * 37) % 50000) / 100 + 10,                        -- de 10,00 a 509,99
       TIMESTAMPADD(SECOND, g * 30, '2026-01-01 00:00:00')
FROM seq;

ANALYZE TABLE pi_orders;

SELECT status, COUNT(*) AS orders FROM pi_orders GROUP BY status ORDER BY status;

CALL pi_check((SELECT COUNT(*) FROM pi_orders) = 1000000, '1.000.000 de pedidos carregados');
CALL pi_check((SELECT COUNT(*) FROM pi_orders WHERE status = 'active') = 10000,
              '10.000 ativos (1%); o resto está concluído');
