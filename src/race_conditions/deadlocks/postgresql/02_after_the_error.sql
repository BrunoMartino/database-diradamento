-- Deadlocks · PostgreSQL · 02: o que sobra depois do erro
--
-- Quando o PostgreSQL aborta a vítima, tudo o que ela fez é desfeito e os
-- locks dela são soltos na hora do erro: quem estava esperando acorda sem
-- depender do ROLLBACK da vítima. O que sobra é o estado da sessão:
-- "transação abortada". Qualquer comando recebe 25P02 até a aplicação
-- mandar ROLLBACK. Não dá para seguir em frente por engano.
--
-- Rodar: tools/run src/race_conditions/deadlocks/postgresql/02_after_the_error.sql

-- @setup
DROP TABLE IF EXISTS orders, products CASCADE;
CREATE TABLE products (
    id    int  PRIMARY KEY,
    name  text NOT NULL,
    stock int  NOT NULL
);
INSERT INTO products (id, name, stock) VALUES (1, 'keyboard', 10), (2, 'mouse', 10), (3, 'cable', 10);

-- @A [linhas 1]
SET deadlock_timeout = '10s';
BEGIN;
UPDATE products SET stock = stock - 1 WHERE id = 1;

-- @B [linhas 1]  B mexe também no produto 3, que ninguém mais disputa
BEGIN;
UPDATE products SET stock = stock - 1 WHERE id = 3;
UPDATE products SET stock = stock - 1 WHERE id = 2;

-- @A [bloqueia, depois linhas 1]
UPDATE products SET stock = stock - 1 WHERE id = 2;

-- @B [bloqueia, depois erro 40P01]  B é a vítima; repare que A acorda antes de qualquer ROLLBACK de B
UPDATE products SET stock = stock - 1 WHERE id = 1;

-- @C [valor 10]  B ainda não mandou ROLLBACK, e o produto 3 já está livre e com o valor antigo
SELECT stock FROM products WHERE id = 3 FOR UPDATE NOWAIT;

-- @C [valor idle in transaction (aborted)]  o que sobrou de B é o estado da sessão
SELECT state FROM pg_stat_activity WHERE state LIKE 'idle in transaction (%' AND datname = current_database();

-- @B [erro 25P02]  B não consegue continuar: todo comando é recusado
UPDATE products SET stock = stock - 1 WHERE id = 1;

-- @B  só o ROLLBACK devolve a sessão; depois dele, repetir a transação do início
ROLLBACK;

-- @A
COMMIT;

-- @check [valor 9/9/10]  o pedido A inteiro, nada do pedido B
SELECT string_agg(stock::text, '/' ORDER BY id) FROM products;
