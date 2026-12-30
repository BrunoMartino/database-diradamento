-- O problema do último item · MySQL · 05: lock otimista
--
-- A linha carrega uma versão; a escrita só passa se a versão ainda for a
-- que foi lida. Com um item, funciona: 1 vende, o outro afeta 0 linhas.
-- Com 5 itens aparece o custo: "0 linhas" quer dizer "alguém mexeu", não
-- "esgotou". Sem repetir, 20 compradores levam 1 item e sobram 4 na
-- prateleira; com retry, os 5 saem, ao preço de tentativas refeitas.
-- E o retry precisa de uma transação nova: dentro da mesma transação
-- REPEATABLE READ a releitura devolve o snapshot antigo.
--
-- Lock otimista só com autorização explícita do desenvolvedor: ver
-- ../../concurrency_control.
--
-- Rodar: tools/run src/race_conditions/last_item_problem/mysql/05_optimistic_lock.sql

-- @setup
DROP TABLE IF EXISTS orders;
DROP TABLE IF EXISTS products;
DROP TABLE IF EXISTS purchase_attempts;
CREATE TABLE products (
    id      INT PRIMARY KEY,
    name    VARCHAR(50) NOT NULL,
    stock   INT NOT NULL,
    version INT NOT NULL DEFAULT 1
) ENGINE = InnoDB;
CREATE TABLE orders (
    id         BIGINT AUTO_INCREMENT PRIMARY KEY,
    product_id INT NOT NULL,
    user_id    INT NOT NULL
) ENGINE = InnoDB;
CREATE TABLE purchase_attempts (attempts INT NOT NULL) ENGINE = InnoDB;
INSERT INTO products (id, name, stock, version) VALUES (42, 'last item', 1, 7);

-- @A [valor 7]  A lê estoque e versão; ninguém trava nada
SELECT version, stock FROM products WHERE id = 42;

-- @B [valor 7]  B lê dentro de uma transação
START TRANSACTION;
SELECT version, stock FROM products WHERE id = 42;

-- @A [linhas 1]  a versão ainda é 7: a venda de A entra e a versão vira 8
UPDATE products SET stock = stock - 1, version = version + 1 WHERE id = 42 AND version = 7;

-- @B [linhas 0]  0 linhas = alguém mexeu antes
UPDATE products SET stock = stock - 1, version = version + 1 WHERE id = 42 AND version = 7;

-- @B [valor 7]  armadilha: na mesma transação, B relê e continua vendo a versão 7 (snapshot)
SELECT version, stock FROM products WHERE id = 42;

-- @B [valor 8]  só uma transação nova enxerga a versão 8 e o estoque 0
ROLLBACK;
SELECT version, stock FROM products WHERE id = 42;

-- 5 itens, 20 compradores que leram a versão 7 e tentam uma vez só.
-- @setup
UPDATE products SET stock = 5, version = 7 WHERE id = 42;

-- @paralelo 20 [ok 20, afetadas 1]  uma venda; os outros 19 ouviram "conflito" com estoque sobrando
UPDATE products SET stock = stock - 1, version = version + 1 WHERE id = 42 AND version = 7;

-- @check [valor 4]  4 itens ficaram sem vender
SELECT stock FROM products WHERE id = 42;

-- Com retry: quem perde relê e tenta de novo até vender ou ver estoque 0.
-- A procedure roda em autocommit: cada leitura é uma transação nova.
-- @setup
UPDATE products SET stock = 5, version = 7 WHERE id = 42;
DROP PROCEDURE IF EXISTS buy_optimistic;

-- @setup [bloco]
CREATE PROCEDURE buy_optimistic(IN p_product INT, IN p_user INT)
BEGIN
    DECLARE v_stock INT;
    DECLARE v_version INT;
    DECLARE v_attempts INT DEFAULT 0;
    DECLARE v_result VARCHAR(20) DEFAULT NULL;
    WHILE v_result IS NULL DO
        SET v_attempts = v_attempts + 1;
        SELECT stock, version INTO v_stock, v_version FROM products WHERE id = p_product;
        IF v_stock <= 0 THEN
            SET v_result = 'sold_out';
        ELSE
            DO SLEEP(0.02);  -- a aplicação trabalhando, sem lock
            UPDATE products SET stock = stock - 1, version = version + 1
            WHERE id = p_product AND version = v_version;
            IF ROW_COUNT() = 1 THEN
                INSERT INTO orders (product_id, user_id) VALUES (p_product, p_user);
                SET v_result = 'sold';
            END IF;
        END IF;
    END WHILE;
    INSERT INTO purchase_attempts VALUES (v_attempts);
    SELECT v_result AS result;
END

-- @paralelo 20 [conta sold 5, conta sold_out 15]  agora os 5 itens saem
CALL buy_optimistic(42, 1001);

-- @check [valor 0]
SELECT stock FROM products WHERE id = 42;

-- @check [valor >20]  tentativas somadas dos 20 compradores: o trabalho refeito
SELECT sum(attempts) FROM purchase_attempts;
