-- Deadlocks · MySQL · 02: o que sobra depois do erro
--
-- No deadlock (1213) o InnoDB desfaz a transação inteira da vítima e solta
-- os locks dela na hora. Não sobra transação nenhuma: a sessão volta ao
-- autocommit sem avisar de novo. Se a aplicação ignorar o erro e seguir
-- com os próximos comandos, cada um é confirmado sozinho, e meia
-- transação fica gravada. O timeout de lock (1205) é diferente: desfaz só
-- o comando, e a transação continua aberta com os locks que já tinha.
--
-- Rodar: tools/run src/race_conditions/deadlocks/mysql/02_after_the_error.sql

-- @setup
DROP TABLE IF EXISTS orders;
DROP TABLE IF EXISTS products;
CREATE TABLE products (
    id    INT PRIMARY KEY,
    name  VARCHAR(50) NOT NULL,
    stock INT NOT NULL
) ENGINE = InnoDB;
INSERT INTO products (id, name, stock) VALUES (1, 'keyboard', 10), (2, 'mouse', 10), (3, 'cable', 10);

-- Parte 1: depois do deadlock.
-- @A [linhas 2]  A altera duas linhas: é a transação mais pesada
START TRANSACTION;
UPDATE products SET stock = stock - 1 WHERE id IN (1, 3);

-- @B [linhas 1]
START TRANSACTION;
UPDATE products SET stock = stock - 1 WHERE id = 2;

-- @A [bloqueia, depois linhas 1]
UPDATE products SET stock = stock - 1 WHERE id = 2;

-- @B [erro 1213]  B é a vítima
UPDATE products SET stock = stock - 1 WHERE id = 1;

-- @B [valor 0]  B não tem mais transação aberta: o InnoDB já desfez tudo
SELECT count(*) FROM information_schema.innodb_trx WHERE trx_mysql_thread_id = CONNECTION_ID();

-- @A  A confirma o pedido dela
COMMIT;

-- @B [linhas 1]  a aplicação de B ignora o erro e segue com "o resto da transação": o comando entra em autocommit
UPDATE products SET stock = stock - 1 WHERE id = 1;

-- @B  o ROLLBACK de B não tem mais o que desfazer
ROLLBACK;

-- @check [valor 8/9]  produto 1 com dois decrementos, produto 2 com um: metade do pedido B ficou gravada
SELECT GROUP_CONCAT(stock ORDER BY id SEPARATOR '/') FROM products WHERE id IN (1, 2);

-- Parte 2: depois do timeout de lock.
-- @setup
UPDATE products SET stock = 10;

-- @A [linhas 1]
START TRANSACTION;
UPDATE products SET stock = stock - 1 WHERE id = 1;

-- @B [linhas 1]
SET SESSION innodb_lock_wait_timeout = 1;
START TRANSACTION;
UPDATE products SET stock = stock - 1 WHERE id = 2;

-- @B [bloqueia, depois erro 1205]  B espera o produto 1 por 1 s e desiste
UPDATE products SET stock = stock - 1 WHERE id = 1;

-- @B [valor 1]  a transação de B continua aberta
SELECT count(*) FROM information_schema.innodb_trx WHERE trx_mysql_thread_id = CONNECTION_ID();

-- @C [erro 3572]  e o produto 2 continua travado por B
SELECT stock FROM products WHERE id = 2 FOR UPDATE NOWAIT;

-- @B  aqui o ROLLBACK é da aplicação
ROLLBACK;

-- @A
ROLLBACK;
