-- O problema do último item · MySQL · 03: lock pessimista
--
-- Travar antes de decidir: SELECT ... FOR UPDATE é uma locking read. O
-- segundo comprador não recebe erro; espera, acorda depois do COMMIT do
-- primeiro, lê stock = 0 (a locking read lê o valor atual, não o snapshot)
-- e a própria lógica dele responde "esgotado".
--
-- Rodar: tools/run src/race_conditions/last_item_problem/mysql/03_pessimistic_lock.sql

-- @setup
DROP TABLE IF EXISTS orders;
DROP TABLE IF EXISTS products;
CREATE TABLE products (
    id    INT PRIMARY KEY,
    name  VARCHAR(50) NOT NULL,
    stock INT NOT NULL
) ENGINE = InnoDB;
CREATE TABLE orders (
    id         BIGINT AUTO_INCREMENT PRIMARY KEY,
    product_id INT NOT NULL,
    user_id    INT NOT NULL
) ENGINE = InnoDB;
INSERT INTO products (id, name, stock) VALUES (42, 'last item', 1);

-- @A [valor 1]  1. LOCK + READ
START TRANSACTION;
SELECT stock FROM products WHERE id = 42 FOR UPDATE;

-- @B [bloqueia, depois valor 0]  B pede a mesma linha: espera na fila
START TRANSACTION;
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
DROP PROCEDURE IF EXISTS buy_locked;

-- @setup [bloco]
CREATE PROCEDURE buy_locked(IN p_product INT, IN p_user INT)
BEGIN
    DECLARE v_stock INT;
    START TRANSACTION;
    SELECT stock INTO v_stock FROM products WHERE id = p_product FOR UPDATE;
    IF v_stock <= 0 THEN
        ROLLBACK;
        SELECT 'sold_out' AS result;
    ELSE
        DO SLEEP(0.05);  -- a aplicação trabalhando com a linha travada
        UPDATE products SET stock = stock - 1 WHERE id = p_product;
        INSERT INTO orders (product_id, user_id) VALUES (p_product, p_user);
        COMMIT;
        SELECT 'sold' AS result;
    END IF;
END

-- @paralelo 20 [conta sold 1, conta sold_out 19]  um item, um "vendido"
CALL buy_locked(42, 1001);

-- @check [valor 0]
SELECT stock FROM products WHERE id = 42;

-- @check [valor 1]
SELECT count(*) FROM orders WHERE product_id = 42;
