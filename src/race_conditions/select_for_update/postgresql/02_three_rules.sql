-- SELECT FOR UPDATE · PostgreSQL · 02: as três regras
--
-- 1. O lock é exclusivo: ninguém mais modifica a linha até o COMMIT ou o
--    ROLLBACK de quem travou.
-- 2. Outro SELECT ... FOR UPDATE na mesma linha espera.
-- 3. SELECT comum continua lendo: lock de escrita não é invisibilidade.
-- E o lock só existe dentro de uma transação: em autocommit ele é solto no
-- fim do próprio SELECT.
--
-- Rodar: tools/run src/race_conditions/select_for_update/postgresql/02_three_rules.sql

-- @setup
DROP TABLE IF EXISTS orders, products CASCADE;
CREATE TABLE products (
    id    int  PRIMARY KEY,
    name  text NOT NULL,
    stock int  NOT NULL
);
INSERT INTO products (id, name, stock) VALUES (1, 'widget', 5);

-- Regra 1: escrita de outra sessão espera, e o ROLLBACK também libera.
-- @A [valor 5]
BEGIN;
SELECT stock FROM products WHERE id = 1 FOR UPDATE;

-- @B [bloqueia, depois linhas 1]  UPDATE em autocommit: fica esperando o lock de A
UPDATE products SET stock = stock + 10 WHERE id = 1;

-- @A  A desiste: o ROLLBACK solta o lock e o UPDATE de B entra
ROLLBACK;

-- @check [valor 15]
SELECT stock FROM products WHERE id = 1;

-- Regra 2: outro FOR UPDATE espera e, ao acordar, lê o valor já gravado.
-- @A [valor 15]
BEGIN;
SELECT stock FROM products WHERE id = 1 FOR UPDATE;

-- @B [bloqueia, depois valor 14]
BEGIN;
SELECT stock FROM products WHERE id = 1 FOR UPDATE;

-- @A
UPDATE products SET stock = stock - 1 WHERE id = 1;
COMMIT;

-- @B
ROLLBACK;

-- Regra 3: leitura comum não espera, e não vê o que ainda não foi confirmado.
-- @A [linhas 1]
BEGIN;
SELECT stock FROM products WHERE id = 1 FOR UPDATE;
UPDATE products SET stock = 0 WHERE id = 1;

-- @B [valor 14]  lê na hora, e lê o último valor confirmado (não há dirty read)
SELECT stock FROM products WHERE id = 1;

-- @A
COMMIT;

-- @B [valor 0]
SELECT stock FROM products WHERE id = 1;

-- No PostgreSQL isso vale em qualquer nível: nem em SERIALIZABLE a leitura comum espera o lock.
-- @A [valor 0]
BEGIN;
SELECT stock FROM products WHERE id = 1 FOR UPDATE;

-- @B [valor 0]
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT stock FROM products WHERE id = 1;

-- @B
COMMIT;

-- @A
COMMIT;

-- Fora de transação não há o que segurar.
-- @A [valor 0]  sem BEGIN: o lock nasce e morre neste comando
SELECT stock FROM products WHERE id = 1 FOR UPDATE;

-- @B [valor 0]  B trava a mesma linha sem esperar ninguém
SELECT stock FROM products WHERE id = 1 FOR UPDATE NOWAIT;
