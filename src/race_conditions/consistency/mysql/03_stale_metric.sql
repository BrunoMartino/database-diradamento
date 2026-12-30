-- Consistência · MySQL · 03: trocar consistência por velocidade numa métrica menos importante
--
-- Total de vendas por produto num painel não é estoque nem dinheiro em
-- movimento: pode estar alguns minutos atrasado. A versão exata (fresh)
-- agrega a tabela de vendas inteira a cada consulta. O MySQL não tem
-- materialized view; a versão atrasada (stale) lê uma tabela de resumo,
-- recalculada de tempos em tempos (aqui, à mão; em produção, por um EVENT
-- ou por um job). Uma venda nova aparece na hora na consulta exata e só
-- depois do recálculo no resumo. O custo de cada leitura aparece nas
-- linhas que o servidor leu para responder: dezenas de milhares contra uma.
--
-- Rodar: tools/run src/race_conditions/consistency/mysql/03_stale_metric.sql

-- @setup
DROP TABLE IF EXISTS shop_sales_by_product;
DROP TABLE IF EXISTS shop_sales;
CREATE TABLE shop_sales (
    id           BIGINT AUTO_INCREMENT PRIMARY KEY,
    product_id   INT NOT NULL,
    amount_cents INT NOT NULL,
    CONSTRAINT shop_sales_amount_positive CHECK (amount_cents > 0)
) ENGINE = InnoDB;
SET SESSION cte_max_recursion_depth = 50000;
INSERT INTO shop_sales (product_id, amount_cents)
WITH RECURSIVE numbers (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < 50000)
SELECT 1 + n % 5, 1000 FROM numbers;
CREATE TABLE shop_sales_by_product (
    product_id  INT PRIMARY KEY,
    sales       BIGINT NOT NULL,
    total_cents BIGINT NOT NULL
) ENGINE = InnoDB;
REPLACE INTO shop_sales_by_product
SELECT product_id, count(*), sum(amount_cents) FROM shop_sales GROUP BY product_id;

-- @app [valor 10000]  fresh: agrega as 50.000 vendas agora
FLUSH STATUS;
SELECT count(*) FROM shop_sales WHERE product_id = 1;

-- @app [valor >=50000]  linhas que o servidor leu para responder a consulta exata
SELECT variable_value AS rows_read FROM performance_schema.session_status WHERE variable_name = 'Handler_read_rnd_next';

-- @app [valor 10000]  stale: lê o resultado pronto, pela chave
FLUSH STATUS;
SELECT sales FROM shop_sales_by_product WHERE product_id = 1;

-- @app [valor 1]  linhas lidas para responder pelo resumo
SELECT CAST(sum(variable_value) AS UNSIGNED) AS rows_read FROM performance_schema.session_status
WHERE variable_name IN ('Handler_read_rnd_next', 'Handler_read_key', 'Handler_read_next', 'Handler_read_first');

-- @app [linhas 1]  entra uma venda nova do produto 1
INSERT INTO shop_sales (product_id, amount_cents) VALUES (1, 1000);

-- @app [valor 10001]  fresh: a venda aparece na hora
SELECT count(*) FROM shop_sales WHERE product_id = 1;

-- @app [valor 10000]  stale: o resumo continua com o número antigo
SELECT sales FROM shop_sales_by_product WHERE product_id = 1;

-- @app  o recálculo é o momento em que a métrica fica em dia
REPLACE INTO shop_sales_by_product
SELECT product_id, count(*), sum(amount_cents) FROM shop_sales GROUP BY product_id;

-- @app [valor 10001]  depois do recálculo, as duas concordam
SELECT sales FROM shop_sales_by_product WHERE product_id = 1;
