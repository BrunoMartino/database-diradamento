-- Índices compostos · PostgreSQL · 00: carga de ci_orders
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
-- Rodar: tools/run src/indexing/composite_indexes/postgresql/00_setup.sql

\ir _helpers.sql

DROP TABLE IF EXISTS ci_orders;
CREATE TABLE ci_orders (
    id          int PRIMARY KEY,
    customer_id int NOT NULL,
    status      text NOT NULL,
    total       numeric(10, 2) NOT NULL,
    created_at  timestamp NOT NULL
);
INSERT INTO ci_orders
SELECT g,
       CASE WHEN g > 1000000 THEN 0 ELSE g % 20000 END,
       (ARRAY['paid', 'paid', 'paid', 'paid', 'paid', 'paid', 'shipped', 'shipped', 'pending', 'canceled'])
           [CASE WHEN g > 1000000 THEN g % 10 ELSE (g / 20000) % 10 END + 1],
       (g::bigint * 7907 % 99991) / 100.0,
       timestamp '2026-01-01' + make_interval(mins => (g::bigint * 7919 % 525600)::int)
FROM generate_series(1, 1100000) g;
VACUUM ANALYZE ci_orders;

\echo '== pedidos do cliente 42, por status =='
\pset tuples_only off
SELECT status, count(*) AS orders FROM ci_orders WHERE customer_id = 42 GROUP BY status ORDER BY orders DESC;
\pset tuples_only on
SELECT ci_check((SELECT count(*) FROM ci_orders WHERE customer_id = 42 AND status = 'paid') = 30,
                'cliente 42: 50 pedidos, 30 deles paid');
SELECT ci_check((SELECT count(*) FROM ci_orders WHERE customer_id = 0) = 100050,
                'cliente 0: 100.050 pedidos');
