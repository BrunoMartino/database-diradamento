-- SELECT FOR UPDATE · PostgreSQL · 07: o alcance do lock
--
-- No PostgreSQL o FOR UPDATE trava exatamente as linhas que a consulta
-- devolve, com ou sem índice na condição, porque o lock fica na própria
-- linha da tabela. Não existe lock de intervalo: numa consulta por faixa,
-- um INSERT de outra sessão dentro da faixa entra sem esperar (phantom).
-- A extensão pgrowlocks mostra quais linhas estão travadas.
--
-- Rodar: tools/run src/race_conditions/select_for_update/postgresql/07_lock_scope.sql

-- @setup
CREATE EXTENSION IF NOT EXISTS pgrowlocks;
DROP TABLE IF EXISTS orders, products CASCADE;
CREATE TABLE products (
    id       int  PRIMARY KEY,
    category text NOT NULL,
    stock    int  NOT NULL
);
INSERT INTO products (id, category, stock) VALUES
    (10, 'toy', 10), (20, 'toy', 10), (30, 'toy', 10), (40, 'book', 10),
    (50, 'toy', 10), (60, 'toy', 10), (70, 'toy', 10), (80, 'book', 10);

-- Parte 1: condição em coluna sem índice. A consulta lê as 8 linhas e trava só as 2 que devolve.
-- @A [linhas 2]
BEGIN;
SELECT id FROM products WHERE category = 'book' FOR UPDATE;

-- @check [linhas 2]  linhas travadas, pela posição física (ctid) e com o modo do lock
SELECT p.id, l.modes FROM pgrowlocks('products') AS l JOIN products AS p ON p.ctid = l.locked_row ORDER BY p.id;

-- @B [linhas 1]  uma linha 'toy', fora do resultado de A: livre, mesmo sem índice em category
UPDATE products SET stock = stock - 1 WHERE id = 30;

-- @B [linhas 1]  e um novo 'book' entra sem esperar: não há gap lock
INSERT INTO products (id, category, stock) VALUES (45, 'book', 10);

-- @B [bloqueia, depois linhas 1]  linha do resultado: espera
UPDATE products SET stock = stock - 1 WHERE id = 40;

-- @A
COMMIT;

-- Parte 2: consulta por faixa. Só as linhas que existem ficam travadas.
-- @setup
DELETE FROM products WHERE id = 45;

-- @A [linhas 3]
BEGIN;
SELECT id FROM products WHERE id BETWEEN 30 AND 50 FOR UPDATE;

-- @check [valor 3]
SELECT count(*) FROM pgrowlocks('products');

-- @B [linhas 1]  INSERT dentro da faixa que A travou: entra sem esperar
INSERT INTO products (id, category, stock) VALUES (35, 'toy', 10);

-- @A [linhas 4]  a mesma consulta de A agora devolve uma linha a mais (phantom, em READ COMMITTED)
SELECT id FROM products WHERE id BETWEEN 30 AND 50 FOR UPDATE;

-- @A
COMMIT;
