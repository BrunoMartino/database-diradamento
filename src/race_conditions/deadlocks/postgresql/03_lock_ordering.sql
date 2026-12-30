-- Deadlocks · PostgreSQL · 03: ordem fixa de lock
--
-- Deadlock precisa de um ciclo, e ciclo precisa de duas transações
-- pegando os mesmos locks em ordens diferentes. Se todas travam na mesma
-- ordem (aqui, id crescente), a segunda espera na primeira linha e o ciclo
-- não se forma. O jeito mais simples de garantir a ordem é travar tudo de
-- uma vez, com ORDER BY, antes de alterar.
--
-- Rodar: tools/run src/race_conditions/deadlocks/postgresql/03_lock_ordering.sql

-- @setup
DROP TABLE IF EXISTS orders, products CASCADE;
CREATE TABLE products (
    id    int  PRIMARY KEY,
    name  text NOT NULL,
    stock int  NOT NULL
);
INSERT INTO products (id, name, stock) VALUES (1, 'keyboard', 10), (2, 'mouse', 10);

-- O pedido B chegou como "produto 2, depois produto 1", mas trava em ordem de id.
-- @A [linhas 2]  A trava os dois produtos, em ordem
BEGIN;
SELECT id FROM products WHERE id IN (1, 2) ORDER BY id FOR UPDATE;

-- @B [bloqueia, depois linhas 2]  B pede os mesmos, na mesma ordem: espera no primeiro, sem segurar nada
BEGIN;
SELECT id FROM products WHERE id IN (2, 1) ORDER BY id FOR UPDATE;

-- @A
UPDATE products SET stock = stock - 1 WHERE id IN (1, 2);
COMMIT;

-- @B  B acorda com os dois locks e segue
UPDATE products SET stock = stock - 1 WHERE id IN (1, 2);
COMMIT;

-- @check [valor 8/8]  os dois pedidos entraram, nenhum erro
SELECT string_agg(stock::text, '/' ORDER BY id) FROM products;

-- 10 pedidos simultâneos, metade em cada ordem (a paridade do pid da conexão escolhe).
-- @setup
UPDATE products SET stock = 10;
CREATE OR REPLACE FUNCTION buy_pair(p_first int, p_second int) RETURNS text AS $$
BEGIN
    UPDATE products SET stock = stock - 1 WHERE id = p_first;
    PERFORM pg_sleep(0.05);  -- a aplicação trabalhando entre um item e outro
    UPDATE products SET stock = stock - 1 WHERE id = p_second;
    RETURN 'ok';
END;
$$ LANGUAGE plpgsql;
CREATE OR REPLACE FUNCTION buy_pair_ordered(p_first int, p_second int) RETURNS text AS $$
BEGIN
    PERFORM 1 FROM products WHERE id IN (p_first, p_second) ORDER BY id FOR UPDATE;
    UPDATE products SET stock = stock - 1 WHERE id = p_first;
    PERFORM pg_sleep(0.05);
    UPDATE products SET stock = stock - 1 WHERE id = p_second;
    RETURN 'ok';
END;
$$ LANGUAGE plpgsql;

-- @paralelo 10 [erro 40P01]  na ordem em que o pedido chegou: deadlock (prazo de 100 ms para o exemplo andar rápido)
SET deadlock_timeout = '100ms';
SELECT buy_pair(1 + pg_backend_pid() % 2, 2 - pg_backend_pid() % 2);

-- @check [valor >0]  estoque que sobrou: pedidos abortados não foram atendidos
SELECT sum(stock) FROM products;

-- @setup
UPDATE products SET stock = 10;

-- @paralelo 10 [ok 10, conta ok 10]  os mesmos pedidos travando em ordem de id: nenhum erro
SET deadlock_timeout = '100ms';
SELECT buy_pair_ordered(1 + pg_backend_pid() % 2, 2 - pg_backend_pid() % 2);

-- @check [valor 0/0]  os 10 pedidos atendidos
SELECT string_agg(stock::text, '/' ORDER BY id) FROM products;
