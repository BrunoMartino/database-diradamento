-- O problema do último item · PostgreSQL · 05: lock otimista
--
-- A linha carrega uma versão; a escrita só passa se a versão ainda for a
-- que foi lida. Com um item, funciona: 1 vende, o outro afeta 0 linhas.
-- Com 5 itens aparece o custo: "0 linhas" quer dizer "alguém mexeu", não
-- "esgotou". Sem repetir, 20 compradores levam 1 item e sobram 4 na
-- prateleira; com retry, os 5 saem, ao preço de tentativas refeitas.
--
-- Lock otimista só com autorização explícita do desenvolvedor: ver
-- ../../concurrency_control.
--
-- Rodar: tools/run src/race_conditions/last_item_problem/postgresql/05_optimistic_lock.sql

-- @setup
DROP TABLE IF EXISTS orders, products CASCADE;
DROP TABLE IF EXISTS purchase_attempts;
CREATE TABLE products (
    id      int  PRIMARY KEY,
    name    text NOT NULL,
    stock   int  NOT NULL,
    version int  NOT NULL DEFAULT 1
);
CREATE TABLE orders (
    id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_id int NOT NULL,
    user_id    int NOT NULL
);
CREATE TABLE purchase_attempts (attempts int NOT NULL);
INSERT INTO products (id, name, stock, version) VALUES (42, 'last item', 1, 7);

-- @A [valor 7]  A lê estoque e versão; ninguém trava nada
SELECT version, stock FROM products WHERE id = 42;

-- @B [valor 7]
SELECT version, stock FROM products WHERE id = 42;

-- @A [linhas 1]  a versão ainda é 7: a venda de A entra e a versão vira 8
UPDATE products SET stock = stock - 1, version = version + 1 WHERE id = 42 AND version = 7;

-- @B [linhas 0]  0 linhas = alguém mexeu antes
UPDATE products SET stock = stock - 1, version = version + 1 WHERE id = 42 AND version = 7;

-- @B [valor 8]  B relê: versão 8, estoque 0. Agora sim sabe que esgotou
SELECT version, stock FROM products WHERE id = 42;

-- 5 itens, 20 compradores que leram a versão 7 e tentam uma vez só.
-- @setup
UPDATE products SET stock = 5, version = 7 WHERE id = 42;

-- @paralelo 20 [ok 20, afetadas 1]  uma venda; os outros 19 ouviram "conflito" com estoque sobrando
UPDATE products SET stock = stock - 1, version = version + 1 WHERE id = 42 AND version = 7;

-- @check [valor 4]  4 itens ficaram sem vender
SELECT stock FROM products WHERE id = 42;

-- Com retry: quem perde relê e tenta de novo até vender ou ver estoque 0.
-- @setup
UPDATE products SET stock = 5, version = 7 WHERE id = 42;
CREATE OR REPLACE FUNCTION buy_optimistic(p_product int, p_user int) RETURNS text AS $$
DECLARE
    v_stock    int;
    v_version  int;
    v_attempts int := 0;
BEGIN
    LOOP
        v_attempts := v_attempts + 1;
        SELECT stock, version INTO v_stock, v_version FROM products WHERE id = p_product;
        IF v_stock <= 0 THEN
            INSERT INTO purchase_attempts VALUES (v_attempts);
            RETURN 'sold_out';
        END IF;
        PERFORM pg_sleep(0.02);  -- a aplicação trabalhando, sem lock
        UPDATE products SET stock = stock - 1, version = version + 1
        WHERE id = p_product AND version = v_version;
        IF FOUND THEN
            INSERT INTO orders (product_id, user_id) VALUES (p_product, p_user);
            INSERT INTO purchase_attempts VALUES (v_attempts);
            RETURN 'sold';
        END IF;
    END LOOP;
END;
$$ LANGUAGE plpgsql;

-- @paralelo 20 [conta sold 5, conta sold_out 15]  agora os 5 itens saem
SELECT buy_optimistic(42, 1001);

-- @check [valor 0]
SELECT stock FROM products WHERE id = 42;

-- @check [valor >20]  tentativas somadas dos 20 compradores: o trabalho refeito
SELECT sum(attempts) FROM purchase_attempts;
