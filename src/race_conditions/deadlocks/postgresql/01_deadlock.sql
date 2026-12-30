-- Deadlocks · PostgreSQL · 01: o ciclo, e quem o banco aborta
--
-- Dois pedidos com os mesmos itens em ordem inversa. A trava o produto 1 e
-- quer o 2; B trava o 2 e quer o 1. Nenhum dos dois pode avançar. O
-- PostgreSQL só procura deadlock depois que uma sessão espera um lock por
-- deadlock_timeout (1 s por padrão), e aborta com 40P01 a sessão que fez a
-- busca e achou o ciclo. Não é a "menor" nem a "mais nova": é aquela cujo
-- prazo venceu primeiro. O cenário muda deadlock_timeout por sessão só
-- para tornar a vítima previsível.
--
-- Rodar: tools/run src/race_conditions/deadlocks/postgresql/01_deadlock.sql

-- @setup
DROP TABLE IF EXISTS orders, products CASCADE;
CREATE TABLE products (
    id    int  PRIMARY KEY,
    name  text NOT NULL,
    stock int  NOT NULL
);
INSERT INTO products (id, name, stock) VALUES (1, 'keyboard', 10), (2, 'mouse', 10);

-- Parte 1: o prazo de B vence primeiro.
-- @A [linhas 1]  pedido A: produto 1, depois produto 2
SET deadlock_timeout = '10s';
BEGIN;
UPDATE products SET stock = stock - 1 WHERE id = 1;

-- @B [linhas 1]  pedido B: produto 2, depois produto 1 (prazo padrão, 1 s)
BEGIN;
UPDATE products SET stock = stock - 1 WHERE id = 2;

-- @A [bloqueia, depois linhas 1]  A quer o produto 2, que está com B
UPDATE products SET stock = stock - 1 WHERE id = 2;

-- @B [bloqueia, depois erro 40P01]  B quer o produto 1, que está com A: ciclo. 1 s depois, B é abortada
UPDATE products SET stock = stock - 1 WHERE id = 1;

-- @A  com B fora, o UPDATE de A já passou: A confirma
COMMIT;

-- @B
ROLLBACK;

-- @check [valor 9/9]  só o pedido A foi gravado
SELECT string_agg(stock::text, '/' ORDER BY id) FROM products;

-- Parte 2: os mesmos comandos na mesma ordem; agora o prazo de A vence primeiro.
-- @A [linhas 1]
SET deadlock_timeout = '3s';
BEGIN;
UPDATE products SET stock = stock - 1 WHERE id = 1;

-- @B [linhas 1]
SET deadlock_timeout = '10s';
BEGIN;
UPDATE products SET stock = stock - 1 WHERE id = 2;

-- @A [bloqueia, depois erro 40P01]  A espera primeiro; 3 s depois, é ela que acha o ciclo e é abortada
UPDATE products SET stock = stock - 1 WHERE id = 2;

-- @B [bloqueia, depois linhas 1]
UPDATE products SET stock = stock - 1 WHERE id = 1;

-- @A
ROLLBACK;

-- @B
COMMIT;

-- @check [valor 8/8]  desta vez só o pedido B foi gravado
SELECT string_agg(stock::text, '/' ORDER BY id) FROM products;
