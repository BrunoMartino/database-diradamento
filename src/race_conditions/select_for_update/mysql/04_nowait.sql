-- SELECT FOR UPDATE · MySQL · 04: NOWAIT e innodb_lock_wait_timeout
--
-- NOWAIT (MySQL 8.0+) troca a espera por um erro imediato: 3572. O limite
-- de espera é innodb_lock_wait_timeout (50 s por padrão, em segundos
-- inteiros); quando estoura, o erro é 1205. Nos dois casos só o comando é
-- desfeito: a transação continua aberta, com tudo o que já fez e os locks
-- que já tinha.
--
-- Rodar: tools/run src/race_conditions/select_for_update/mysql/04_nowait.sql

-- @setup
DROP TABLE IF EXISTS orders;
DROP TABLE IF EXISTS products;
CREATE TABLE products (
    id    INT PRIMARY KEY,
    name  VARCHAR(50) NOT NULL,
    stock INT NOT NULL
) ENGINE = InnoDB;
INSERT INTO products (id, name, stock) VALUES (1, 'widget', 5), (2, 'gadget', 5);

-- @A [valor 5]
START TRANSACTION;
SELECT stock FROM products WHERE id = 1 FOR UPDATE;

-- @B [linhas 1]  B abre a transação e faz uma escrita em outra linha
START TRANSACTION;
UPDATE products SET stock = stock - 1 WHERE id = 2;

-- @B [erro 3572]  não espera: erro na hora
SELECT stock FROM products WHERE id = 1 FOR UPDATE NOWAIT;

-- @B [valor 4]  a transação de B continua aberta e a escrita anterior continua nela
SELECT stock FROM products WHERE id = 2;

-- @B [valor 1]
SELECT count(*) FROM information_schema.innodb_trx WHERE trx_mysql_thread_id = CONNECTION_ID();

-- @B [bloqueia, depois erro 1205]  sem NOWAIT, com o limite em 1 s: espera e desiste
SET SESSION innodb_lock_wait_timeout = 1;
SELECT stock FROM products WHERE id = 1 FOR UPDATE;

-- @B [valor 1]  de novo: só o comando foi desfeito, a transação segue aberta
SELECT count(*) FROM information_schema.innodb_trx WHERE trx_mysql_thread_id = CONNECTION_ID();

-- @B
ROLLBACK;

-- @A
COMMIT;

-- @B [valor 5]  com a linha livre, NOWAIT trava e devolve a linha normalmente
START TRANSACTION;
SELECT stock FROM products WHERE id = 1 FOR UPDATE NOWAIT;

-- @B
ROLLBACK;
