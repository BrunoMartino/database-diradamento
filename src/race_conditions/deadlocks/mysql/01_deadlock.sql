-- Deadlocks · MySQL · 01: o ciclo, e quem o banco aborta
--
-- Dois pedidos com os mesmos itens em ordem inversa. A trava o produto 1 e
-- quer o 2; B trava o 2 e quer o 1. Nenhum dos dois pode avançar. O InnoDB
-- procura o ciclo no momento em que um lock precisa esperar: a detecção é
-- imediata. A vítima, que recebe o erro 1213 (SQLSTATE 40001), é a
-- transação mais leve, a que alterou menos linhas; no empate, neste teste,
-- foi a que fechou o ciclo.
--
-- Rodar: tools/run src/race_conditions/deadlocks/mysql/01_deadlock.sql

-- @setup
DROP TABLE IF EXISTS orders;
DROP TABLE IF EXISTS products;
CREATE TABLE products (
    id    INT PRIMARY KEY,
    name  VARCHAR(50) NOT NULL,
    stock INT NOT NULL
) ENGINE = InnoDB;
INSERT INTO products (id, name, stock) VALUES
    (1, 'keyboard', 10), (2, 'mouse', 10), (3, 'cable', 10), (4, 'hub', 10), (5, 'stand', 10);

-- Parte 1: as duas transações alteraram uma linha cada.
-- @A [linhas 1]  pedido A: produto 1, depois produto 2
START TRANSACTION;
UPDATE products SET stock = stock - 1 WHERE id = 1;

-- @B [linhas 1]  pedido B: produto 2, depois produto 1
START TRANSACTION;
UPDATE products SET stock = stock - 1 WHERE id = 2;

-- @A [bloqueia, depois linhas 1]  A quer o produto 2, que está com B
UPDATE products SET stock = stock - 1 WHERE id = 2;

-- @B [erro 1213]  B quer o produto 1, que está com A: ciclo. O erro vem na hora, para B
UPDATE products SET stock = stock - 1 WHERE id = 1;

-- @A  com B fora, o UPDATE de A já passou: A confirma
COMMIT;

-- @check [valor 9/9]  só o pedido A foi gravado
SELECT GROUP_CONCAT(stock ORDER BY id SEPARATOR '/') FROM products WHERE id IN (1, 2);

-- Parte 2: os mesmos comandos, mas B já tinha alterado outras 3 linhas. Agora a mais leve é A.
-- @A [linhas 1]
START TRANSACTION;
UPDATE products SET stock = stock - 1 WHERE id = 1;

-- @B [linhas 3]
START TRANSACTION;
UPDATE products SET stock = stock - 1 WHERE id = 2;
UPDATE products SET stock = stock - 1 WHERE id IN (3, 4, 5);

-- @A [bloqueia, depois erro 1213]  A espera...
UPDATE products SET stock = stock - 1 WHERE id = 2;

-- @B [linhas 1]  ...B fecha o ciclo, e quem é abortada é A, que estava esperando
UPDATE products SET stock = stock - 1 WHERE id = 1;

-- @B
COMMIT;

-- @check [valor 8/8]  desta vez só o pedido B foi gravado
SELECT GROUP_CONCAT(stock ORDER BY id SEPARATOR '/') FROM products WHERE id IN (1, 2);
