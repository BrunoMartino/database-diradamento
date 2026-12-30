-- O problema do último item · PostgreSQL · 03: lock pessimista
--
-- Travar antes de decidir: SELECT ... FOR UPDATE. O segundo comprador não
-- recebe erro; espera, acorda depois do COMMIT do primeiro, lê stock = 0 e
-- a própria lógica dele responde "esgotado".
--
-- Rodar: tools/run src/race_conditions/last_item_problem/postgresql/03_pessimistic_lock.sql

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

-- @A [valor 1]  1. LOCK + READ
BEGIN;
SELECT stock FROM products WHERE id = 42 FOR UPDATE;

-- @B [bloqueia, depois valor 0]  B pede a mesma linha: espera na fila
BEGIN;
SELECT stock FROM products WHERE id = 42 FOR UPDATE;

-- @A [linhas 1]  2. CHECK (stock > 0, na aplicação)  3. UPDATE
UPDATE products SET stock = stock - 1 WHERE id = 42;
INSERT INTO orders (product_id, user_id) VALUES (42, 1001);

-- @A  4. COMMIT: libera o lock; B acorda e lê 0
COMMIT;

-- @B  a aplicação de B vê stock = 0: desiste e responde "esgotado" (409)
ROLLBACK;

-- @check [valor 0]
SELECT stock FROM products WHERE id = 42;

-- @check [valor 1]
SELECT count(*) FROM orders WHERE product_id = 42;

-- Os mesmos 20 compradores do exemplo 01, agora travando antes de decidir.
-- @setup
TRUNCATE orders;
UPDATE products SET stock = 1 WHERE id = 42;
CREATE OR REPLACE FUNCTION buy_locked(p_product int, p_user int) RETURNS text AS $$
DECLARE
    v_stock int;
BEGIN
    SELECT stock INTO v_stock FROM products WHERE id = p_product FOR UPDATE;
    IF v_stock <= 0 THEN
        RETURN 'sold_out';
    END IF;
    PERFORM pg_sleep(0.05);  -- a aplicação trabalhando com a linha travada
    UPDATE products SET stock = stock - 1 WHERE id = p_product;
    INSERT INTO orders (product_id, user_id) VALUES (p_product, p_user);
    RETURN 'sold';
END;
$$ LANGUAGE plpgsql;

-- @paralelo 20 [conta sold 1, conta sold_out 19]  um item, um "vendido"
SELECT buy_locked(42, 1001);

-- @check [valor 0]
SELECT stock FROM products WHERE id = 42;

-- @check [valor 1]
SELECT count(*) FROM orders WHERE product_id = 42;
