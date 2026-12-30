-- SELECT FOR UPDATE · MySQL · 07: o alcance do lock
--
-- No InnoDB o lock fica no registro do índice que a consulta percorre, não
-- na "linha do resultado". Em REPEATABLE READ (o padrão):
--   * sem índice na condição, a consulta percorre a tabela inteira e trava
--     tudo o que leu, inclusive as linhas que descartou;
--   * com índice, trava as entradas que casam e o intervalo em volta delas
--     (gap lock), para que ninguém insira um phantom;
--   * numa consulta por faixa, cada registro vem com o intervalo anterior
--     (next-key lock): INSERT dentro da faixa espera.
-- performance_schema.data_locks mostra cada lock. Em READ COMMITTED o
-- InnoDB não usa gap lock e solta a linha que não casou com a condição.
--
-- Rodar: tools/run src/race_conditions/select_for_update/mysql/07_lock_scope.sql

-- @setup
DROP TABLE IF EXISTS orders;
DROP TABLE IF EXISTS products;
CREATE TABLE products (
    id       INT PRIMARY KEY,
    category VARCHAR(20) NOT NULL,
    stock    INT NOT NULL
) ENGINE = InnoDB;
INSERT INTO products (id, category, stock) VALUES
    (10, 'toy', 10), (20, 'toy', 10), (30, 'toy', 10), (40, 'book', 10),
    (50, 'toy', 10), (60, 'toy', 10), (70, 'toy', 10), (80, 'book', 10);

-- Parte 1: condição em coluna sem índice. A consulta devolve 2 linhas e trava as 8.
-- @A [linhas 2]
START TRANSACTION;
SELECT id FROM products WHERE category = 'book' FOR UPDATE;

-- @check [linhas 9]  8 registros da chave primária + o "supremum" (o fim do índice)
SELECT index_name, lock_mode, lock_data FROM performance_schema.data_locks
WHERE object_name = 'products' AND lock_type = 'RECORD' ORDER BY index_name, lock_data + 0;

-- @B [bloqueia, depois linhas 1]  uma linha 'toy', fora do resultado de A: espera mesmo assim
UPDATE products SET stock = stock - 1 WHERE id = 30;

-- @A
COMMIT;

-- Parte 2: a mesma consulta com índice em category.
-- @setup
CREATE INDEX products_category ON products (category);

-- @A [linhas 2]
START TRANSACTION;
SELECT id FROM products WHERE category = 'book' FOR UPDATE;

-- @check [linhas 5]  2 entradas do índice + 2 linhas da tabela + o intervalo até a próxima categoria
SELECT index_name, lock_mode, lock_data FROM performance_schema.data_locks
WHERE object_name = 'products' AND lock_type = 'RECORD' ORDER BY index_name DESC, lock_data;

-- @B [linhas 1]  a linha 'toy' agora está livre
UPDATE products SET stock = stock - 1 WHERE id = 30;

-- @B [bloqueia, depois linhas 1]  mas um novo 'book' não entra: o gap lock segura o INSERT (sem phantom)
INSERT INTO products (id, category, stock) VALUES (45, 'book', 10);

-- @A
COMMIT;

-- Parte 3: consulta por faixa na chave primária.
-- @setup
TRUNCATE TABLE products;
INSERT INTO products (id, category, stock) VALUES
    (10, 'toy', 10), (20, 'toy', 10), (30, 'toy', 10), (40, 'book', 10),
    (50, 'toy', 10), (60, 'toy', 10), (70, 'toy', 10), (80, 'book', 10);

-- @A [linhas 3]
START TRANSACTION;
SELECT id FROM products WHERE id BETWEEN 30 AND 50 FOR UPDATE;

-- @check [linhas 3]  X,REC_NOT_GAP = só o registro; X = registro + intervalo anterior (next-key)
SELECT index_name, lock_mode, lock_data FROM performance_schema.data_locks
WHERE object_name = 'products' AND lock_type = 'RECORD' ORDER BY lock_data + 0;

-- @B [linhas 1]  fora da faixa: entra
INSERT INTO products (id, category, stock) VALUES (55, 'toy', 10);

-- @B [bloqueia, depois linhas 1]  dentro da faixa (entre 30 e 40): espera
INSERT INTO products (id, category, stock) VALUES (35, 'toy', 10);

-- @A
COMMIT;

-- @A [linhas 2]  faixa aberta até o fim da tabela
START TRANSACTION;
SELECT id FROM products WHERE id > 60 FOR UPDATE;

-- @check [linhas 3]  70, 80 e o supremum: o intervalo depois do último registro também fica travado
SELECT index_name, lock_mode, lock_data FROM performance_schema.data_locks
WHERE object_name = 'products' AND lock_type = 'RECORD' ORDER BY lock_data + 0;

-- @B [bloqueia, depois linhas 1]  qualquer id novo acima de 80 espera
INSERT INTO products (id, category, stock) VALUES (99, 'toy', 10);

-- @A
COMMIT;

-- Parte 4: READ COMMITTED. Sem índice em stock, e mesmo assim só a linha que casa fica travada.
-- @setup
TRUNCATE TABLE products;
INSERT INTO products (id, category, stock) VALUES
    (10, 'toy', 10), (20, 'toy', 10), (30, 'toy', 10), (40, 'book', 10),
    (50, 'toy', 10), (60, 'toy', 10), (70, 'toy', 10), (80, 'book', 10);
UPDATE products SET stock = 3 WHERE id = 40;

-- @A [linhas 1]
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
START TRANSACTION;
SELECT id FROM products WHERE stock < 5 FOR UPDATE;

-- @check [linhas 1]  um lock, sem intervalo
SELECT index_name, lock_mode, lock_data FROM performance_schema.data_locks
WHERE object_name = 'products' AND lock_type = 'RECORD' ORDER BY lock_data + 0;

-- @B [linhas 1]  linha que não casou: livre
UPDATE products SET stock = stock - 1 WHERE id = 30;

-- @B [linhas 1]  e INSERT que casaria com a condição entra: READ COMMITTED aceita o phantom
INSERT INTO products (id, category, stock) VALUES (45, 'book', 1);

-- @A [linhas 2]  a mesma consulta de A agora devolve uma linha a mais
SELECT id FROM products WHERE stock < 5 FOR UPDATE;

-- @A
COMMIT;

-- Parte 5: o deadlock da fila do exemplo 05, visto pelos locks.
-- @setup
DROP TABLE IF EXISTS jobs;
CREATE TABLE jobs (
    id      INT AUTO_INCREMENT PRIMARY KEY,
    payload VARCHAR(50) NOT NULL,
    status  VARCHAR(20) NOT NULL DEFAULT 'pending',
    KEY jobs_status_id (status, id)
) ENGINE = InnoDB;
INSERT INTO jobs (payload) VALUES ('job 1'), ('job 2'), ('job 3');

-- @A [valor 1]
START TRANSACTION;
SELECT id FROM jobs WHERE status = 'pending' ORDER BY id LIMIT 1 FOR UPDATE;

-- @B [bloqueia, depois erro 1213]  B espera a entrada ('pending', 1) do índice, com o intervalo anterior
START TRANSACTION;
SELECT id FROM jobs WHERE status = 'pending' ORDER BY id LIMIT 1 FOR UPDATE;

-- @check [linhas 3]  A tem a entrada do índice e a linha; B está em WAITING na mesma entrada
SELECT index_name, lock_mode, lock_status, lock_data FROM performance_schema.data_locks
WHERE object_name = 'jobs' AND lock_type = 'RECORD' ORDER BY lock_status, index_name;

-- @A [linhas 1]  'done' vem antes de 'pending' no índice: a nova entrada cai no intervalo que B pediu. A espera B, B espera A
UPDATE jobs SET status = 'done' WHERE id = 1;

-- @A
COMMIT;
