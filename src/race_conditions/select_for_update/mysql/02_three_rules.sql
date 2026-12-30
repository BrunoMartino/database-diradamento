-- SELECT FOR UPDATE · MySQL · 02: as três regras
--
-- 1. O lock é exclusivo: ninguém mais modifica a linha até o COMMIT ou o
--    ROLLBACK de quem travou.
-- 2. Outro SELECT ... FOR UPDATE na mesma linha espera.
-- 3. SELECT comum continua lendo: lock de escrita não é invisibilidade.
--    (No InnoDB isso depende do isolamento: em SERIALIZABLE a leitura espera.)
-- E o lock só existe dentro de uma transação: em autocommit ele é solto no
-- fim do próprio SELECT.
--
-- Rodar: tools/run src/race_conditions/select_for_update/mysql/02_three_rules.sql

-- @setup
DROP TABLE IF EXISTS orders;
DROP TABLE IF EXISTS products;
CREATE TABLE products (
    id    INT PRIMARY KEY,
    name  VARCHAR(50) NOT NULL,
    stock INT NOT NULL
) ENGINE = InnoDB;
INSERT INTO products (id, name, stock) VALUES (1, 'widget', 5);

-- Regra 1: escrita de outra sessão espera, e o ROLLBACK também libera.
-- @A [valor 5]
START TRANSACTION;
SELECT stock FROM products WHERE id = 1 FOR UPDATE;

-- @B [bloqueia, depois linhas 1]  UPDATE em autocommit: fica esperando o lock de A
UPDATE products SET stock = stock + 10 WHERE id = 1;

-- @A  A desiste: o ROLLBACK solta o lock e o UPDATE de B entra
ROLLBACK;

-- @check [valor 15]
SELECT stock FROM products WHERE id = 1;

-- Regra 2: outro FOR UPDATE espera e, ao acordar, lê o valor já gravado.
-- @A [valor 15]
START TRANSACTION;
SELECT stock FROM products WHERE id = 1 FOR UPDATE;

-- @B [bloqueia, depois valor 14]
START TRANSACTION;
SELECT stock FROM products WHERE id = 1 FOR UPDATE;

-- @A
UPDATE products SET stock = stock - 1 WHERE id = 1;
COMMIT;

-- @B
ROLLBACK;

-- Regra 3: leitura comum não espera, e não vê o que ainda não foi confirmado.
-- @A [linhas 1]
START TRANSACTION;
SELECT stock FROM products WHERE id = 1 FOR UPDATE;
UPDATE products SET stock = 0 WHERE id = 1;

-- @B [valor 14]  lê na hora, e lê o último valor confirmado (não há dirty read)
SELECT stock FROM products WHERE id = 1;

-- @A
COMMIT;

-- @B [valor 0]
SELECT stock FROM products WHERE id = 1;

-- "Depende do isolamento": em SERIALIZABLE o InnoDB trata todo SELECT comum como FOR SHARE, e aí a leitura espera.
-- @A [valor 0]
START TRANSACTION;
SELECT stock FROM products WHERE id = 1 FOR UPDATE;

-- @B [bloqueia, depois valor 0]
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
START TRANSACTION;
SELECT stock FROM products WHERE id = 1;

-- @A
COMMIT;

-- @B
COMMIT;

-- Fora de transação não há o que segurar.
-- @A [valor 0]  sem START TRANSACTION: o lock nasce e morre neste comando
SELECT stock FROM products WHERE id = 1 FOR UPDATE;

-- @B [valor 0]  B trava a mesma linha sem esperar ninguém
SELECT stock FROM products WHERE id = 1 FOR UPDATE NOWAIT;
