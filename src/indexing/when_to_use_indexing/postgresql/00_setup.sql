-- Quando usar índice · PostgreSQL · 00: carga das tabelas dos exemplos 01 e 02
--
-- wi_t          1.000.000 de linhas, colunas f1 e f2, um índice em cada uma.
--               f1: o valor 0 ocupa 75% da tabela; 1 a 5 ocupam 5% cada; 99 aparece em 3 linhas.
--               f2: 20 valores, 5% cada, independentes de f1.
-- wi_customers  1.000.000 de clientes com índice em state:
--               999.996 na Califórnia (CA), 3 no Texas (TX), 1 na Flórida (FL).
--
-- Os valores saem de fórmulas sobre o id, para os três bancos terem as mesmas contagens.
--
-- Rodar: tools/run src/indexing/when_to_use_indexing/postgresql/00_setup.sql

\ir _helpers.sql

DROP TABLE IF EXISTS wi_t;
CREATE TABLE wi_t (
    id      int  PRIMARY KEY,
    f1      int  NOT NULL,
    f2      int  NOT NULL,
    payload text NOT NULL
);
INSERT INTO wi_t
SELECT g,
       CASE WHEN g IN (250000, 500000, 750000) THEN 99
            WHEN g % 4 < 3 THEN 0
            ELSE (g / 4) % 5 + 1 END,
       (g / 20) % 20,
       repeat('x', 60)
FROM generate_series(1, 1000000) g;
CREATE INDEX wi_t_f1_idx ON wi_t (f1);
CREATE INDEX wi_t_f2_idx ON wi_t (f2);

DROP TABLE IF EXISTS wi_customers;
CREATE TABLE wi_customers (
    id    int  PRIMARY KEY,
    name  text NOT NULL,
    state text NOT NULL
);
INSERT INTO wi_customers
SELECT g,
       'customer ' || g,
       CASE WHEN g IN (250000, 500000, 750000) THEN 'TX'
            WHEN g = 999999 THEN 'FL'
            ELSE 'CA' END
FROM generate_series(1, 1000000) g;
CREATE INDEX wi_customers_state_idx ON wi_customers (state);

-- VACUUM marca as páginas como visíveis; ANALYZE coleta as estatísticas que o planner usa.
VACUUM ANALYZE wi_t;
VACUUM ANALYZE wi_customers;

\echo '== distribuição de f1 em wi_t =='
\pset tuples_only off
SELECT f1, count(*) AS rows, round(100.0 * count(*) / sum(count(*)) OVER (), 2) AS pct
FROM wi_t GROUP BY f1 ORDER BY f1;
\pset tuples_only on

SELECT wi_check((SELECT count(*) FROM wi_t WHERE f1 = 1 AND f2 = 4) = 2500,
                'f1 = 1 (50.000 linhas) e f2 = 4 (50.000 linhas) juntos sobram 2.500');
SELECT wi_check((SELECT count(*) FROM wi_customers WHERE state <> 'CA') = 4,
                'wi_customers: 999.996 em CA, 3 em TX, 1 em FL');
