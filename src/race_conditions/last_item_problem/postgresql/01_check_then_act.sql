-- O problema do último item · PostgreSQL · 01: check-then-act
--
-- Estoque = 1 e dois cliques ao mesmo tempo. As duas requisições leem
-- stock = 1, as duas decidem vender na aplicação e as duas gravam: dois
-- pedidos para um item e estoque em -1 (overselling).
--
-- Rodar: tools/run src/race_conditions/last_item_problem/postgresql/01_check_then_act.sql

-- @setup
DROP TABLE IF EXISTS orders, products CASCADE;
CREATE TABLE products (
    id    int  PRIMARY KEY,
    name  text NOT NULL,
    stock int  NOT NULL
);
CREATE TABLE orders (
    id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_id int NOT NULL,
    user_id    int NOT NULL
);
INSERT INTO products (id, name, stock) VALUES (42, 'last item', 1);

-- @A [valor 1]  A lê: sobrou 1
SELECT stock FROM products WHERE id = 42;

-- @B [valor 1]  B lê o mesmo estado, antes de A gravar
SELECT stock FROM products WHERE id = 42;

-- @A [linhas 1]  a aplicação de A viu stock > 0: vende
UPDATE products SET stock = stock - 1 WHERE id = 42;
INSERT INTO orders (product_id, user_id) VALUES (42, 1001);

-- @B [linhas 1]  a aplicação de B decidiu com um valor que já não vale: vende também
UPDATE products SET stock = stock - 1 WHERE id = 42;
INSERT INTO orders (product_id, user_id) VALUES (42, 1002);

-- @check [valor -1]  estoque negativo
SELECT stock FROM products WHERE id = 42;

-- @check [valor 2]  dois pedidos para um item
SELECT count(*) FROM orders WHERE product_id = 42;

-- A mesma corrida com 20 compradores de uma vez. A função faz o papel da
-- aplicação: lê, "pensa" 50 ms e grava.
-- @setup
TRUNCATE orders;
UPDATE products SET stock = 1 WHERE id = 42;
CREATE OR REPLACE FUNCTION buy_naive(p_product int, p_user int) RETURNS text AS $$
DECLARE
    v_stock int;
BEGIN
    SELECT stock INTO v_stock FROM products WHERE id = p_product;
    IF v_stock <= 0 THEN
        RETURN 'sold_out';
    END IF;
    PERFORM pg_sleep(0.05);  -- a aplicação trabalhando entre ler e gravar
    UPDATE products SET stock = stock - 1 WHERE id = p_product;
    INSERT INTO orders (product_id, user_id) VALUES (p_product, p_user);
    RETURN 'sold';
END;
$$ LANGUAGE plpgsql;

-- @paralelo 20 [conta sold >1]  um item, vários "vendido"
SELECT buy_naive(42, 1001);

-- @check [valor <0]  o estoque ficou negativo
SELECT stock FROM products WHERE id = 42;

-- @check [valor >1]  e há mais de um pedido
SELECT count(*) FROM orders WHERE product_id = 42;
