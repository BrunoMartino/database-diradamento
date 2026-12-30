-- Deadlocks · MySQL · 03: ordem fixa de lock
--
-- Deadlock precisa de um ciclo, e ciclo precisa de duas transações
-- pegando os mesmos locks em ordens diferentes. Se todas travam na mesma
-- ordem (aqui, id crescente), a segunda espera na primeira linha e o ciclo
-- não se forma. O jeito mais simples de garantir a ordem é travar tudo de
-- uma vez, com ORDER BY, antes de alterar.
--
-- Rodar: tools/run src/race_conditions/deadlocks/mysql/03_lock_ordering.sql

-- @setup
DROP TABLE IF EXISTS orders;
DROP TABLE IF EXISTS products;
CREATE TABLE products (
    id    INT PRIMARY KEY,
    name  VARCHAR(50) NOT NULL,
    stock INT NOT NULL
) ENGINE = InnoDB;
INSERT INTO products (id, name, stock) VALUES (1, 'keyboard', 10), (2, 'mouse', 10);

-- O pedido B chegou como "produto 2, depois produto 1", mas trava em ordem de id.
-- @A [linhas 2]  A trava os dois produtos, em ordem
START TRANSACTION;
SELECT id FROM products WHERE id IN (1, 2) ORDER BY id FOR UPDATE;

-- @B [bloqueia, depois linhas 2]  B pede os mesmos, na mesma ordem: espera no primeiro, sem segurar nada
START TRANSACTION;
SELECT id FROM products WHERE id IN (2, 1) ORDER BY id FOR UPDATE;

-- @A
UPDATE products SET stock = stock - 1 WHERE id IN (1, 2);
COMMIT;

-- @B  B acorda com os dois locks e segue
UPDATE products SET stock = stock - 1 WHERE id IN (1, 2);
COMMIT;

-- @check [valor 8/8]  os dois pedidos entraram, nenhum erro
SELECT GROUP_CONCAT(stock ORDER BY id SEPARATOR '/') FROM products;

-- 10 pedidos simultâneos, metade em cada ordem (a paridade do id da conexão escolhe).
-- @setup
UPDATE products SET stock = 10;
DROP PROCEDURE IF EXISTS buy_pair;
DROP PROCEDURE IF EXISTS buy_pair_ordered;

-- @setup [bloco]
CREATE PROCEDURE buy_pair(IN p_first INT, IN p_second INT)
BEGIN
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    UPDATE products SET stock = stock - 1 WHERE id = p_first;
    DO SLEEP(0.05);  -- a aplicação trabalhando entre um item e outro
    UPDATE products SET stock = stock - 1 WHERE id = p_second;
    COMMIT;
    SELECT 'ok' AS result;
END

-- @setup [bloco]
CREATE PROCEDURE buy_pair_ordered(IN p_first INT, IN p_second INT)
BEGIN
    DECLARE v_locked INT;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    START TRANSACTION;
    SELECT count(*) INTO v_locked FROM (
        SELECT id FROM products WHERE id IN (p_first, p_second) ORDER BY id FOR UPDATE
    ) AS locked;
    UPDATE products SET stock = stock - 1 WHERE id = p_first;
    DO SLEEP(0.05);
    UPDATE products SET stock = stock - 1 WHERE id = p_second;
    COMMIT;
    SELECT 'ok' AS result;
END

-- @paralelo 10 [erro 1213]  na ordem em que o pedido chegou: deadlock
CALL buy_pair(1 + CONNECTION_ID() % 2, 2 - CONNECTION_ID() % 2);

-- @check [valor >0]  estoque que sobrou: pedidos abortados não foram atendidos
SELECT sum(stock) FROM products;

-- @setup
UPDATE products SET stock = 10;

-- @paralelo 10 [ok 10, conta ok 10]  os mesmos pedidos travando em ordem de id: nenhum erro
CALL buy_pair_ordered(1 + CONNECTION_ID() % 2, 2 - CONNECTION_ID() % 2);

-- @check [valor 0/0]  os 10 pedidos atendidos
SELECT GROUP_CONCAT(stock ORDER BY id SEPARATOR '/') FROM products;
