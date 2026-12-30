-- Deadlocks · PostgreSQL · 04: retry como parte do desenho
--
-- Quando a ordem dos locks não está sob controle (várias tabelas, código
-- de terceiros, triggers), o deadlock vai acontecer, e o erro 40P01 passa
-- a ser um desfecho esperado: desfazer, esperar um instante e repetir a
-- transação inteira, com limite de tentativas. Na aplicação isso é
-- "ROLLBACK e executar de novo". Aqui a função faz o mesmo papel com um
-- bloco EXCEPTION, que funciona como savepoint: o que o bloco fez é
-- desfeito e os locks dele são soltos antes da nova tentativa.
--
-- Rodar: tools/run src/race_conditions/deadlocks/postgresql/04_retry.sql

-- @setup
DROP TABLE IF EXISTS orders, products CASCADE;
DROP TABLE IF EXISTS purchase_attempts;
CREATE TABLE products (
    id    int  PRIMARY KEY,
    name  text NOT NULL,
    stock int  NOT NULL
);
CREATE TABLE purchase_attempts (attempts int NOT NULL);
INSERT INTO products (id, name, stock) VALUES (1, 'keyboard', 10), (2, 'mouse', 10);
CREATE OR REPLACE FUNCTION buy_pair_with_retry(p_first int, p_second int) RETURNS text AS $$
DECLARE
    v_attempts int := 0;
BEGIN
    LOOP
        v_attempts := v_attempts + 1;
        BEGIN
            UPDATE products SET stock = stock - 1 WHERE id = p_first;
            PERFORM pg_sleep(0.05);  -- a aplicação trabalhando entre um item e outro
            UPDATE products SET stock = stock - 1 WHERE id = p_second;
            INSERT INTO purchase_attempts VALUES (v_attempts);
            RETURN 'ok';
        EXCEPTION WHEN deadlock_detected THEN
            IF v_attempts >= 50 THEN
                RAISE;  -- limite de tentativas: desiste e devolve o erro (alto aqui, porque o cenário força a disputa)
            END IF;
            PERFORM pg_sleep(random() * 0.05 * v_attempts);  -- espera aleatória, maior a cada tentativa
        END;
    END LOOP;
END;
$$ LANGUAGE plpgsql;

-- 10 pedidos simultâneos, metade em cada ordem, sem ordem fixa de lock.
-- @paralelo 10 [ok 10, conta ok 10]  os deadlocks acontecem, e nenhum chega ao cliente
SET deadlock_timeout = '100ms';
SELECT buy_pair_with_retry(1 + pg_backend_pid() % 2, 2 - pg_backend_pid() % 2);

-- @check [valor 0/0]  os 10 pedidos atendidos
SELECT string_agg(stock::text, '/' ORDER BY id) FROM products;

-- @check [valor >10]  tentativas somadas: acima de 10, o que passou de 10 foi deadlock repetido
SELECT sum(attempts) FROM purchase_attempts;
