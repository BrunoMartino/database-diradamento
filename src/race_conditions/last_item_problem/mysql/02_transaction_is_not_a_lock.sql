-- O problema do último item · MySQL · 02: transação não é lock
--
-- "Mas eu já uso transação com REPEATABLE READ." No InnoDB o SELECT comum
-- é uma leitura consistente sem lock: lê de um snapshot e não impede
-- ninguém de mexer na linha depois. As duas transações leem 1, as duas
-- vendem, e o estoque vai a -1. Isolamento define o que a transação
-- enxerga, não quem pode escrever.
--
-- Rodar: tools/run src/race_conditions/last_item_problem/mysql/02_transaction_is_not_a_lock.sql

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

-- @A [valor REPEATABLE-READ]  o nível padrão do InnoDB
SELECT @@transaction_isolation;

-- @A [valor 1]
START TRANSACTION;
SELECT stock FROM products WHERE id = 42;

-- @B [valor 1]  a leitura de A não impede a de B, nem deixa lock na linha
START TRANSACTION;
SELECT stock FROM products WHERE id = 42;

-- @A [linhas 1]
UPDATE products SET stock = stock - 1 WHERE id = 42;
INSERT INTO orders (product_id, user_id) VALUES (42, 1001);

-- @A
COMMIT;

-- @B [valor 1]  o snapshot de B continua mostrando 1, mesmo depois do commit de A
SELECT stock FROM products WHERE id = 42;

-- @B [linhas 1]  e a escrita de B passa: o UPDATE age sobre a linha atual (0), não sobre o snapshot
UPDATE products SET stock = stock - 1 WHERE id = 42;
INSERT INTO orders (product_id, user_id) VALUES (42, 1002);

-- @B [valor -1]  só agora B enxerga o resultado, porque a linha passou a ser dele
SELECT stock FROM products WHERE id = 42;

-- @B
COMMIT;

-- @check [valor -1]  as duas transações foram atômicas, e o estoque ficou negativo
SELECT stock FROM products WHERE id = 42;

-- @check [valor 2]
SELECT count(*) FROM orders WHERE product_id = 42;

-- 20 compradores, cada um na sua transação REPEATABLE READ.
-- @setup
TRUNCATE orders;
UPDATE products SET stock = 1 WHERE id = 42;
DROP PROCEDURE IF EXISTS buy_in_transaction;

-- @setup [bloco]
CREATE PROCEDURE buy_in_transaction(IN p_product INT, IN p_user INT)
BEGIN
    DECLARE v_stock INT;
    START TRANSACTION;
    SELECT stock INTO v_stock FROM products WHERE id = p_product;
    IF v_stock <= 0 THEN
        ROLLBACK;
        SELECT 'sold_out' AS result;
    ELSE
        DO SLEEP(0.05);
        UPDATE products SET stock = stock - 1 WHERE id = p_product;
        INSERT INTO orders (product_id, user_id) VALUES (p_product, p_user);
        COMMIT;
        SELECT 'sold' AS result;
    END IF;
END

-- @paralelo 20 [ok 20, conta sold >1]  nenhum erro, e a venda dupla continua
CALL buy_in_transaction(42, 1001);

-- @check [valor <0]
SELECT stock FROM products WHERE id = 42;
