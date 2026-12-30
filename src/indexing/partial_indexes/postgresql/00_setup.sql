-- Índices parciais · PostgreSQL · 00: carga
--
-- Cria pi_orders com 1.000.000 de pedidos. Os 10.000 mais recentes (1%)
-- estão 'active'; os outros 990.000 estão 'completed'. É a tabela que os
-- exemplos 01 e 03 pressupõem. Os valores saem de fórmulas sobre o id, para
-- PostgreSQL, MySQL e MongoDB terem exatamente as mesmas linhas.
--
-- Rodar: tools/run src/indexing/partial_indexes/postgresql/00_setup.sql

\ir _helpers.sql

DROP TABLE IF EXISTS pi_orders;
CREATE TABLE pi_orders (
    id          int           PRIMARY KEY,
    customer_id int           NOT NULL,
    status      text          NOT NULL,
    total       numeric(10,2) NOT NULL,
    created_at  timestamptz   NOT NULL
);

INSERT INTO pi_orders
SELECT g,
       (g::bigint * 7919) % 20000 + 1,                                 -- 20.000 clientes, 50 pedidos cada
       CASE WHEN g > 990000 THEN 'active' ELSE 'completed' END,
       ((g::bigint * 37) % 50000) / 100.0 + 10,                        -- de 10,00 a 509,99
       timestamptz '2026-01-01 00:00:00+00' + g * interval '30 seconds'
FROM generate_series(1, 1000000) AS g;

-- VACUUM marca as páginas como "todas visíveis" (necessário para o
-- index-only scan) e ANALYZE dá ao planner a distribuição de status.
VACUUM (ANALYZE) pi_orders;

\pset tuples_only off
SELECT status, count(*) AS orders FROM pi_orders GROUP BY status ORDER BY status;
SELECT pg_size_pretty(pg_relation_size('pi_orders')) AS table_size,
       pg_relation_size('pi_orders') / 8192 AS table_pages;
\pset tuples_only on

SELECT pi_check((SELECT count(*) FROM pi_orders) = 1000000, '1.000.000 de pedidos carregados');
SELECT pi_check((SELECT count(*) FROM pi_orders WHERE status = 'active') = 10000,
                '10.000 ativos (1%); o resto está concluído');
