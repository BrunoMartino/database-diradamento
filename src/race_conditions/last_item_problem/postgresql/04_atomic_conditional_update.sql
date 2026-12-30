-- O problema do último item · PostgreSQL · 04: update atômico condicional
--
-- Sem leitura prévia: a condição vai para dentro da escrita e o banco
-- decide. Quem perdeu não recebe erro, recebe "0 linhas afetadas". O UPDATE
-- trava a linha por conta própria: o segundo espera o primeiro terminar e
-- reavalia o WHERE com o valor novo.
--
-- Rodar: tools/run src/race_conditions/last_item_problem/postgresql/04_atomic_conditional_update.sql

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

-- @A [linhas 1]  1 linha afetada = vendeu
BEGIN;
UPDATE products SET stock = stock - 1 WHERE id = 42 AND stock > 0;

-- @B [bloqueia, depois linhas 0]  o UPDATE de B espera o de A e reavalia: 0 linhas = esgotado
BEGIN;
UPDATE products SET stock = stock - 1 WHERE id = 42 AND stock > 0;

-- @A  A cria o pedido na mesma transação
INSERT INTO orders (product_id, user_id) VALUES (42, 1001);
COMMIT;

-- @B  0 linhas afetadas: não cria pedido, responde "esgotado" (409)
ROLLBACK;

-- @check [valor 0]
SELECT stock FROM products WHERE id = 42;

-- Se quem chegou primeiro desiste, a venda fica para o segundo.
-- @setup
UPDATE products SET stock = 1 WHERE id = 42;
TRUNCATE orders;

-- @A [linhas 1]
BEGIN;
UPDATE products SET stock = stock - 1 WHERE id = 42 AND stock > 0;

-- @B [bloqueia, depois linhas 1]  B espera; com o ROLLBACK de A, o item volta e B leva
UPDATE products SET stock = stock - 1 WHERE id = 42 AND stock > 0;

-- @A
ROLLBACK;

-- @check [valor 0]
SELECT stock FROM products WHERE id = 42;

-- 20 compradores, sem função e sem transação explícita: só o UPDATE.
-- @setup
UPDATE products SET stock = 1 WHERE id = 42;

-- @paralelo 20 [ok 20, afetadas 1]  nenhum erro, uma linha afetada no total
UPDATE products SET stock = stock - 1 WHERE id = 42 AND stock > 0;

-- @check [valor 0]
SELECT stock FROM products WHERE id = 42;

-- O fluxo completo (decremento + pedido) com 20 compradores e 5 itens.
-- @setup
UPDATE products SET stock = 5 WHERE id = 42;
CREATE OR REPLACE FUNCTION buy_atomic(p_product int, p_user int) RETURNS text AS $$
BEGIN
    UPDATE products SET stock = stock - 1 WHERE id = p_product AND stock > 0;
    IF NOT FOUND THEN
        RETURN 'sold_out';
    END IF;
    INSERT INTO orders (product_id, user_id) VALUES (p_product, p_user);
    RETURN 'sold';
END;
$$ LANGUAGE plpgsql;

-- @paralelo 20 [conta sold 5, conta sold_out 15]  5 itens, 5 "vendido", nenhuma tentativa repetida
SELECT buy_atomic(42, 1001);

-- @check [valor 0]
SELECT stock FROM products WHERE id = 42;

-- @check [valor 5]
SELECT count(*) FROM orders WHERE product_id = 42;
