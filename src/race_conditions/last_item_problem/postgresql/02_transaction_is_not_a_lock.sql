-- O problema do último item · PostgreSQL · 02: transação não é lock
--
-- Envolver o código ingênuo numa transação não fecha a corrida. No nível
-- padrão (READ COMMITTED) as duas transações leem 1, as duas vendem e o
-- estoque vai a -1. Em REPEATABLE READ o PostgreSQL não trava a leitura,
-- mas percebe na escrita que a linha mudou depois do snapshot e aborta
-- quem grava por último com 40001: detecta, não serializa.
--
-- Rodar: tools/run src/race_conditions/last_item_problem/postgresql/02_transaction_is_not_a_lock.sql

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

-- Parte 1: READ COMMITTED, o nível padrão.
-- @A [valor 1]
BEGIN;
SELECT stock FROM products WHERE id = 42;

-- @B [valor 1]  a leitura de A não impede a de B, nem deixa lock na linha
BEGIN;
SELECT stock FROM products WHERE id = 42;

-- @A [linhas 1]
UPDATE products SET stock = stock - 1 WHERE id = 42;
INSERT INTO orders (product_id, user_id) VALUES (42, 1001);

-- @A
COMMIT;

-- @B [linhas 1]  B decidiu com stock = 1 e grava: nada o impede
UPDATE products SET stock = stock - 1 WHERE id = 42;
INSERT INTO orders (product_id, user_id) VALUES (42, 1002);

-- @B
COMMIT;

-- @check [valor -1]  as duas transações foram atômicas, e o estoque ficou negativo
SELECT stock FROM products WHERE id = 42;

-- Parte 2: REPEATABLE READ.
-- @setup
TRUNCATE orders;
UPDATE products SET stock = 1 WHERE id = 42;

-- @A [valor 1]
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT stock FROM products WHERE id = 42;

-- @B [valor 1]
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT stock FROM products WHERE id = 42;

-- @A [linhas 1]
UPDATE products SET stock = stock - 1 WHERE id = 42;
INSERT INTO orders (product_id, user_id) VALUES (42, 1001);

-- @A
COMMIT;

-- @B [valor 1]  o snapshot de B continua mostrando 1, mesmo depois do commit de A
SELECT stock FROM products WHERE id = 42;

-- @B [erro 40001]  a escrita é recusada: a linha mudou depois do snapshot de B
UPDATE products SET stock = stock - 1 WHERE id = 42;

-- @B  transação abortada: ROLLBACK e repetir do início (aí B lê 0 e responde "esgotado")
ROLLBACK;

-- @check [valor 0]
SELECT stock FROM products WHERE id = 42;

-- @check [valor 1]  um pedido só
SELECT count(*) FROM orders WHERE product_id = 42;
