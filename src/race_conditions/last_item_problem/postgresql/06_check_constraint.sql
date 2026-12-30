-- O problema do último item · PostgreSQL · 06: o que o CHECK segura
--
-- CHECK (stock >= 0) confere o valor gravado, não a decisão que levou a
-- ele. Ele barra o estoque negativo quando a escrita é relativa
-- (stock = stock - 1): a venda a mais vira o erro 23514. Não barra o lost
-- update de quem grava o valor que calculou na aplicação: duas transações
-- leem 10, as duas gravam 9, o CHECK aceita e um decremento some.
--
-- Rodar: tools/run src/race_conditions/last_item_problem/postgresql/06_check_constraint.sql

-- @setup
DROP TABLE IF EXISTS orders, products CASCADE;
CREATE TABLE products (
    id    int  PRIMARY KEY,
    name  text NOT NULL,
    stock int  NOT NULL CONSTRAINT stock_not_negative CHECK (stock >= 0)
);
CREATE TABLE orders (
    id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_id int NOT NULL,
    user_id    int NOT NULL
);
INSERT INTO products (id, name, stock) VALUES (42, 'last item', 1);

-- Parte 1: o que o CHECK segura. Último item, escrita relativa.
-- @A [valor 1]
BEGIN;
SELECT stock FROM products WHERE id = 42;

-- @B [valor 1]
BEGIN;
SELECT stock FROM products WHERE id = 42;

-- @A [linhas 1]
INSERT INTO orders (product_id, user_id) VALUES (42, 1001);
UPDATE products SET stock = stock - 1 WHERE id = 42;

-- @A
COMMIT;

-- @B [erro 23514]  1 - 1 - 1 = -1: o banco recusa a escrita de B
INSERT INTO orders (product_id, user_id) VALUES (42, 1002);
UPDATE products SET stock = stock - 1 WHERE id = 42;

-- @B  o erro abortou a transação inteira: o COMMIT de B responde ROLLBACK
COMMIT;

-- @check [valor 0]  o estoque não ficou negativo
SELECT stock FROM products WHERE id = 42;

-- @check [valor 1]  e o pedido de B foi desfeito junto; B recebeu um erro em vez de "esgotado"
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
-- @setup
TRUNCATE orders;
UPDATE products SET stock = 1 WHERE id = 42;
CREATE OR REPLACE FUNCTION buy_naive_relative(p_product int, p_user int) RETURNS text AS $$
DECLARE
    v_stock int;
BEGIN
    SELECT stock INTO v_stock FROM products WHERE id = p_product;
    IF v_stock <= 0 THEN
        RETURN 'sold_out';
    END IF;
    PERFORM pg_sleep(0.05);
    INSERT INTO orders (product_id, user_id) VALUES (p_product, p_user);
    UPDATE products SET stock = stock - 1 WHERE id = p_product;
    RETURN 'sold';
END;
$$ LANGUAGE plpgsql;
CREATE OR REPLACE FUNCTION buy_naive_absolute(p_product int, p_user int) RETURNS text AS $$
DECLARE
    v_stock int;
BEGIN
    SELECT stock INTO v_stock FROM products WHERE id = p_product;
    IF v_stock <= 0 THEN
        RETURN 'sold_out';
    END IF;
    PERFORM pg_sleep(0.05);
    INSERT INTO orders (product_id, user_id) VALUES (p_product, p_user);
    UPDATE products SET stock = v_stock - 1 WHERE id = p_product;
    RETURN 'sold';
END;
$$ LANGUAGE plpgsql;

-- @paralelo 20 [conta sold 1, erro 23514]  escrita relativa: 1 vende, os outros recebem erro
SELECT buy_naive_relative(42, 1001);

-- @check [valor 1]  o erro desfez o pedido de quem perdeu: a função inteira é uma transação
SELECT count(*) FROM orders WHERE product_id = 42;

-- @setup
TRUNCATE orders;
UPDATE products SET stock = 1 WHERE id = 42;

-- @paralelo 20 [ok 20, conta sold >1]  escrita absoluta: o CHECK não vê nada de errado
SELECT buy_naive_absolute(42, 1001);

-- @check [valor 0]  estoque "correto"...
SELECT stock FROM products WHERE id = 42;

-- @check [valor >1]  ...e vários pedidos para um item
SELECT count(*) FROM orders WHERE product_id = 42;
