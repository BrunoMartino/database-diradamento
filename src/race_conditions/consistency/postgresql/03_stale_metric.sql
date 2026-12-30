-- Consistência · PostgreSQL · 03: trocar consistência por velocidade numa métrica menos importante
--
-- Total de vendas por produto num painel não é estoque nem dinheiro em
-- movimento: pode estar alguns minutos atrasado. A versão exata (fresh)
-- agrega a tabela de vendas inteira a cada consulta. A versão atrasada
-- (stale) lê uma materialized view, que guarda o resultado pronto e só
-- muda no REFRESH. Uma venda nova aparece na hora na consulta exata e só
-- depois do REFRESH na view. O custo de cada leitura aparece no tamanho do
-- que é lido: centenas de páginas contra uma.
--
-- Rodar: tools/run src/race_conditions/consistency/postgresql/03_stale_metric.sql

-- @setup
DROP MATERIALIZED VIEW IF EXISTS shop_sales_by_product;
DROP TABLE IF EXISTS shop_sales;
CREATE TABLE shop_sales (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_id   int NOT NULL,
    amount_cents int NOT NULL CHECK (amount_cents > 0)
);
INSERT INTO shop_sales (product_id, amount_cents)
SELECT 1 + n % 5, 1000 FROM generate_series(1, 50000) AS n;
CREATE MATERIALIZED VIEW shop_sales_by_product AS
SELECT product_id, count(*) AS sales, sum(amount_cents) AS total_cents
FROM shop_sales GROUP BY product_id;

-- @app [valor 10000]  fresh: agrega as 50.000 vendas agora
SELECT count(*) FROM shop_sales WHERE product_id = 1;

-- @app [valor 10000]  stale: lê o resultado pronto
SELECT sales FROM shop_sales_by_product WHERE product_id = 1;

-- @app [valor >200]  o que cada leitura tem para percorrer, em páginas de 8 kB: a tabela...
SELECT pg_relation_size('shop_sales') / 8192 AS table_pages;

-- @app [valor 1]  ...contra a view
SELECT pg_relation_size('shop_sales_by_product') / 8192 AS view_pages;

-- @app [linhas 1]  entra uma venda nova do produto 1
INSERT INTO shop_sales (product_id, amount_cents) VALUES (1, 1000);

-- @app [valor 10001]  fresh: a venda aparece na hora
SELECT count(*) FROM shop_sales WHERE product_id = 1;

-- @app [valor 10000]  stale: a view continua com o número antigo
SELECT sales FROM shop_sales_by_product WHERE product_id = 1;

-- @app  o REFRESH é o momento em que a métrica fica em dia
REFRESH MATERIALIZED VIEW shop_sales_by_product;

-- @app [valor 10001]  depois do REFRESH, as duas concordam
SELECT sales FROM shop_sales_by_product WHERE product_id = 1;
