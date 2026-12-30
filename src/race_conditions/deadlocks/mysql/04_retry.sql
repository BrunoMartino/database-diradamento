-- Deadlocks · MySQL · 04: retry como parte do desenho
--
-- Quando a ordem dos locks não está sob controle (várias tabelas, código
-- de terceiros, triggers), o deadlock vai acontecer, e o erro 1213 passa a
-- ser um desfecho esperado: a transação já foi desfeita pelo InnoDB; a
-- aplicação espera um instante e a repete inteira, com limite de
-- tentativas. A procedure faz esse papel com um handler para o 1213.
--
-- Rodar: tools/run src/race_conditions/deadlocks/mysql/04_retry.sql

-- @setup
DROP TABLE IF EXISTS orders;
DROP TABLE IF EXISTS products;
DROP TABLE IF EXISTS purchase_attempts;
CREATE TABLE products (
    id    INT PRIMARY KEY,
    name  VARCHAR(50) NOT NULL,
    stock INT NOT NULL
) ENGINE = InnoDB;
CREATE TABLE purchase_attempts (attempts INT NOT NULL) ENGINE = InnoDB;
INSERT INTO products (id, name, stock) VALUES (1, 'keyboard', 10), (2, 'mouse', 10);
DROP PROCEDURE IF EXISTS buy_pair_with_retry;

-- @setup [bloco]
CREATE PROCEDURE buy_pair_with_retry(IN p_first INT, IN p_second INT)
BEGIN
    DECLARE v_attempts INT DEFAULT 0;
    DECLARE v_done BOOLEAN DEFAULT FALSE;
    WHILE NOT v_done DO
        SET v_attempts = v_attempts + 1;
        BEGIN
            DECLARE EXIT HANDLER FOR 1213
            BEGIN
                IF v_attempts >= 50 THEN
                    RESIGNAL;  -- limite de tentativas: desiste e devolve o erro (alto aqui, porque o cenário força a disputa)
                END IF;
                DO SLEEP(RAND() * 0.05 * v_attempts);  -- espera aleatória, maior a cada tentativa
            END;
            START TRANSACTION;
            UPDATE products SET stock = stock - 1 WHERE id = p_first;
            DO SLEEP(0.05);  -- a aplicação trabalhando entre um item e outro
            UPDATE products SET stock = stock - 1 WHERE id = p_second;
            COMMIT;
            SET v_done = TRUE;
        END;
    END WHILE;
    INSERT INTO purchase_attempts VALUES (v_attempts);
    SELECT 'ok' AS result;
END

-- 10 pedidos simultâneos, metade em cada ordem, sem ordem fixa de lock.
-- @paralelo 10 [ok 10, conta ok 10]  os deadlocks acontecem, e nenhum chega ao cliente
CALL buy_pair_with_retry(1 + CONNECTION_ID() % 2, 2 - CONNECTION_ID() % 2);

-- @check [valor 0/0]  os 10 pedidos atendidos
SELECT GROUP_CONCAT(stock ORDER BY id SEPARATOR '/') FROM products;

-- @check [valor >10]  tentativas somadas: acima de 10, o que passou de 10 foi deadlock repetido
SELECT sum(attempts) FROM purchase_attempts;
