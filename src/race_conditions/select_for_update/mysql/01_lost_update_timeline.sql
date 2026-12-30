-- SELECT FOR UPDATE · MySQL · 01: lost update, sem lock e com FOR UPDATE
--
-- A mesma linha do tempo duas vezes. Sem lock, as duas transações leem
-- stock = 1, as duas gravam stock = 0 e uma atualização se perde: dois
-- pedidos, um decremento. Com FOR UPDATE, a segunda espera, acorda depois
-- do COMMIT da primeira, lê stock = 0 e a própria lógica dela recusa.
--
-- Rodar: tools/run src/race_conditions/select_for_update/mysql/01_lost_update_timeline.sql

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
    user_id    INT NOT NULL,
    quantity   INT NOT NULL
) ENGINE = InnoDB;
INSERT INTO products (id, name, stock) VALUES (1, 'widget', 1);

-- Sem lock.
-- @T1 [valor 1]  t1: T1 lê stock = 1
START TRANSACTION;
SELECT stock FROM products WHERE id = 1;

-- @T2 [valor 1]  t2: T2 lê stock = 1
START TRANSACTION;
SELECT stock FROM products WHERE id = 1;

-- @T1 [linhas 1]  t3: T1 calculou 1 - 1 e grava 0
UPDATE products SET stock = 0 WHERE id = 1;
INSERT INTO orders (product_id, user_id, quantity) VALUES (1, 1001, 1);

-- @T2 [bloqueia, depois linhas 0]  t4: T2 calculou o mesmo e grava 0; o UPDATE espera o COMMIT de T1 e passa
UPDATE products SET stock = 0 WHERE id = 1;

-- @T1  t5: os dois inserem o pedido e confirmam
COMMIT;

-- @T2
INSERT INTO orders (product_id, user_id, quantity) VALUES (1, 1002, 1);
COMMIT;

-- @check [valor 2]  dois pedidos...
SELECT count(*) FROM orders WHERE product_id = 1;

-- @check [valor 0]  ...e um decremento só
SELECT stock FROM products WHERE id = 1;

-- Com FOR UPDATE.
-- @setup
TRUNCATE orders;
UPDATE products SET stock = 1 WHERE id = 1;

-- @T1 [valor 1]  t1: T1 lê e trava a linha
START TRANSACTION;
SELECT stock FROM products WHERE id = 1 FOR UPDATE;

-- @T2 [bloqueia, depois valor 0]  t2: T2 pede a mesma linha e espera
START TRANSACTION;
SELECT stock FROM products WHERE id = 1 FOR UPDATE;

-- @T1 [linhas 1]  t3: T1 grava; T2 continua esperando
UPDATE products SET stock = stock - 1 WHERE id = 1;
INSERT INTO orders (product_id, user_id, quantity) VALUES (1, 1001, 1);

-- @T1  t4: COMMIT libera o lock; T2 acorda e lê stock = 0
COMMIT;

-- @T2  t5: a lógica de T2 recusa: "esgotado"
ROLLBACK;

-- @check [valor 1]  um pedido
SELECT count(*) FROM orders WHERE product_id = 1;

-- @check [valor 0]  um decremento
SELECT stock FROM products WHERE id = 1;
