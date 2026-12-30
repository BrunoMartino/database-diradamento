-- Índices compostos · MySQL · 00: carga de ci_orders
--
-- ci_orders  1.100.000 pedidos.
--   ids 1 a 1.000.000: 20.000 clientes (customer_id 0 a 19.999) com 50 pedidos cada,
--                      espalhados pela tabela: 30 paid, 10 shipped, 5 pending, 5 canceled.
--   ids acima disso:   100.000 pedidos a mais do cliente 0 (60% paid), o "cliente grande" que os
--                      exemplos usam quando o trecho lido do índice precisa ser grande.
--   created_at:        um minuto qualquer de 2026, sem relação com cliente ou status.
--   total:             0,00 a 999,90.
--
-- Os valores saem de fórmulas sobre o id, para os três bancos terem as mesmas contagens.
-- Os exemplos seguintes criam e removem os próprios índices.
--
-- Rodar: tools/run src/indexing/composite_indexes/mysql/00_setup.sql

source src/indexing/composite_indexes/mysql/_helpers.sql

SET SESSION cte_max_recursion_depth = 1100000;

DROP TABLE IF EXISTS ci_orders;
CREATE TABLE ci_orders (
    id          INT PRIMARY KEY,
    customer_id INT NOT NULL,
    status      VARCHAR(10) NOT NULL,
    total       DECIMAL(10, 2) NOT NULL,
    created_at  DATETIME NOT NULL
) ENGINE = InnoDB;
INSERT INTO ci_orders
WITH RECURSIVE seq (g) AS (SELECT 1 UNION ALL SELECT g + 1 FROM seq WHERE g < 1100000)
SELECT g,
       IF(g > 1000000, 0, g % 20000),
       ELT(IF(g > 1000000, g % 10, (g DIV 20000) % 10) + 1,
           'paid', 'paid', 'paid', 'paid', 'paid', 'paid', 'shipped', 'shipped', 'pending', 'canceled'),
       (g * 7907 % 99991) / 100,
       TIMESTAMPADD(MINUTE, g * 7919 % 525600, '2026-01-01')
FROM seq;
ANALYZE TABLE ci_orders;

SELECT '== pedidos do cliente 42, por status ==' AS '';
SELECT status, COUNT(*) AS orders FROM ci_orders WHERE customer_id = 42 GROUP BY status ORDER BY orders DESC, status;
CALL ci_check((SELECT COUNT(*) FROM ci_orders WHERE customer_id = 42 AND status = 'paid') = 30,
              'cliente 42: 50 pedidos, 30 deles paid');
CALL ci_check((SELECT COUNT(*) FROM ci_orders WHERE customer_id = 0) = 100050,
              'cliente 0: 100.050 pedidos');
