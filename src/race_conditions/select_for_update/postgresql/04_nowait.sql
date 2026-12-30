-- SELECT FOR UPDATE · PostgreSQL · 04: NOWAIT e lock_timeout
--
-- NOWAIT troca a espera por um erro imediato: SQLSTATE 55P03
-- (lock_not_available). lock_timeout é o meio-termo: espera até um limite
-- e falha com o mesmo 55P03. Nos dois casos o erro aborta a transação: o
-- próximo comando recebe 25P02 até o ROLLBACK.
--
-- Rodar: tools/run src/race_conditions/select_for_update/postgresql/04_nowait.sql

-- @setup
DROP TABLE IF EXISTS orders, products CASCADE;
CREATE TABLE products (
    id    int  PRIMARY KEY,
    name  text NOT NULL,
    stock int  NOT NULL
);
INSERT INTO products (id, name, stock) VALUES (1, 'widget', 5);

-- @A [valor 5]
BEGIN;
SELECT stock FROM products WHERE id = 1 FOR UPDATE;

-- @B [erro 55P03]  não espera: erro na hora
BEGIN;
SELECT stock FROM products WHERE id = 1 FOR UPDATE NOWAIT;

-- @B [erro 25P02]  a transação de B ficou abortada: qualquer comando é recusado
SELECT 1;

-- @B
ROLLBACK;

-- @B [bloqueia, depois erro 55P03]  com lock_timeout: espera 1,5 s e desiste, com o mesmo código
BEGIN;
SET LOCAL lock_timeout = '1500ms';
SELECT stock FROM products WHERE id = 1 FOR UPDATE;

-- @B
ROLLBACK;

-- @A
COMMIT;

-- @B [valor 5]  com a linha livre, NOWAIT trava e devolve a linha normalmente
BEGIN;
SELECT stock FROM products WHERE id = 1 FOR UPDATE NOWAIT;

-- @B
ROLLBACK;
