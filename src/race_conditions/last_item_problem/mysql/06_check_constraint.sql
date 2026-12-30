-- O problema do último item · MySQL · 06: o que o CHECK segura
--
-- CHECK (stock >= 0) confere o valor gravado, não a decisão que levou a
-- ele. Ele barra o estoque negativo quando a escrita é relativa
-- (stock = stock - 1): a venda a mais vira o erro 3819. Não barra o lost
-- update de quem grava o valor que calculou na aplicação. E no MySQL o
-- erro desfaz só o comando: se a aplicação der COMMIT depois dele, o
-- pedido já inserido na transação fica gravado.
--
-- Rodar: tools/run src/race_conditions/last_item_problem/mysql/06_check_constraint.sql

-- @setup
DROP TABLE IF EXISTS orders;
DROP TABLE IF EXISTS products;
CREATE TABLE products (
    id    INT PRIMARY KEY,
    name  VARCHAR(50) NOT NULL,
    stock INT NOT NULL,
    CONSTRAINT stock_not_negative CHECK (stock >= 0)
) ENGINE = InnoDB;
CREATE TABLE orders (
    id         BIGINT AUTO_INCREMENT PRIMARY KEY,
    product_id INT NOT NULL,
    user_id    INT NOT NULL
) ENGINE = InnoDB;
INSERT INTO products (id, name, stock) VALUES (42, 'last item', 1);

-- Parte 1: o que o CHECK segura. Último item, escrita relativa.
-- @A [valor 1]
START TRANSACTION;
SELECT stock FROM products WHERE id = 42;

-- @B [valor 1]
START TRANSACTION;
SELECT stock FROM products WHERE id = 42;

-- @A [linhas 1]
INSERT INTO orders (product_id, user_id) VALUES (42, 1001);
UPDATE products SET stock = stock - 1 WHERE id = 42;

-- @A
COMMIT;

-- @B [erro 3819]  1 - 1 - 1 = -1: o banco recusa a escrita de B
INSERT INTO orders (product_id, user_id) VALUES (42, 1002);
UPDATE products SET stock = stock - 1 WHERE id = 42;

-- @B  o erro desfez só o UPDATE: a transação de B continua aberta, com o pedido dentro
COMMIT;

-- @check [valor 0]  o estoque não ficou negativo...
SELECT stock FROM products WHERE id = 42;

-- @check [valor 2]  ...mas o pedido de B foi gravado: a aplicação tinha de dar ROLLBACK
SELECT count(*) FROM orders WHERE product_id = 42;

-- Parte 2: o que o CHECK não segura. Estoque 10, cada um grava o valor que calculou.
-- @setup
TRUNCATE orders;
UPDATE products SET stock = 10 WHERE id = 42;

-- @A [valor 10]
SELECT stock FROM products WHERE id = 42;

-- @B [valor 10]
SELECT stock FROM products WHERE id = 42;

-- @A [linhas 1]  10 - 1 = 9
UPDATE products SET stock = 9 WHERE id = 42;
INSERT INTO orders (product_id, user_id) VALUES (42, 1001);

-- @B [linhas 1]  também 10 - 1 = 9: o CHECK aceita, 9 >= 0
UPDATE products SET stock = 9 WHERE id = 42;
INSERT INTO orders (product_id, user_id) VALUES (42, 1002);

-- @check [valor 9]  dois pedidos, um decremento: sumiu uma unidade
SELECT stock FROM products WHERE id = 42;

-- @check [valor 2]
SELECT count(*) FROM orders WHERE product_id = 42;

-- Parte 3: 20 compradores no último item, código ingênuo, com o CHECK na tabela.
-- O handler faz o que a aplicação tem de fazer: ROLLBACK em qualquer erro.
-- @setup
TRUNCATE orders;
UPDATE products SET stock = 1 WHERE id = 42;
DROP PROCEDURE IF EXISTS buy_naive_relative;
DROP PROCEDURE IF EXISTS buy_naive_absolute;

-- @setup [bloco]
CREATE PROCEDURE buy_naive_relative(IN p_product INT, IN p_user INT)
BEGIN
    DECLARE v_stock INT;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    SELECT stock INTO v_stock FROM products WHERE id = p_product;
    IF v_stock <= 0 THEN
        ROLLBACK;
        SELECT 'sold_out' AS result;
    ELSE
        DO SLEEP(0.05);
        INSERT INTO orders (product_id, user_id) VALUES (p_product, p_user);
        UPDATE products SET stock = stock - 1 WHERE id = p_product;
        COMMIT;
        SELECT 'sold' AS result;
    END IF;
END

-- @setup [bloco]
CREATE PROCEDURE buy_naive_absolute(IN p_product INT, IN p_user INT)
BEGIN
    DECLARE v_stock INT;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    SELECT stock INTO v_stock FROM products WHERE id = p_product;
    IF v_stock <= 0 THEN
        ROLLBACK;
        SELECT 'sold_out' AS result;
    ELSE
        DO SLEEP(0.05);
        INSERT INTO orders (product_id, user_id) VALUES (p_product, p_user);
        UPDATE products SET stock = v_stock - 1 WHERE id = p_product;
        COMMIT;
        SELECT 'sold' AS result;
    END IF;
END

-- @paralelo 20 [conta sold 1, erro 3819]  escrita relativa: 1 vende, os outros recebem erro
CALL buy_naive_relative(42, 1001);

-- @check [valor 1]  com o ROLLBACK no tratamento do erro, só um pedido
SELECT count(*) FROM orders WHERE product_id = 42;

-- @setup
TRUNCATE orders;
UPDATE products SET stock = 1 WHERE id = 42;

-- @paralelo 20 [ok 20, conta sold >1]  escrita absoluta: o CHECK não vê nada de errado
CALL buy_naive_absolute(42, 1001);

-- @check [valor 0]  estoque "correto"...
SELECT stock FROM products WHERE id = 42;

-- @check [valor >1]  ...e vários pedidos para um item
SELECT count(*) FROM orders WHERE product_id = 42;

-- Parte 4: coluna UNSIGNED faz o mesmo papel do CHECK, com outro erro.
-- @setup
DROP TABLE IF EXISTS orders;
DROP TABLE IF EXISTS products;
CREATE TABLE products (
    id    INT PRIMARY KEY,
    name  VARCHAR(50) NOT NULL,
    stock INT UNSIGNED NOT NULL
) ENGINE = InnoDB;
INSERT INTO products (id, name, stock) VALUES (42, 'last item', 0);

-- @A [erro 1690]  0 - 1 não cabe em UNSIGNED
UPDATE products SET stock = stock - 1 WHERE id = 42;
