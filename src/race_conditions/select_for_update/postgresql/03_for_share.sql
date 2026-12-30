-- SELECT FOR UPDATE · PostgreSQL · 03: FOR SHARE
--
-- FOR SHARE é o lock compartilhado: vários leitores seguram a linha ao
-- mesmo tempo, e quem quer escrever espera todos. Serve para "ninguém mexe
-- nisto enquanto eu uso", não para "vou alterar": duas transações que
-- pegam FOR SHARE e depois tentam gravar esperam uma pela outra, e o banco
-- aborta uma com deadlock (40P01).
--
-- Rodar: tools/run src/race_conditions/select_for_update/postgresql/03_for_share.sql

-- @setup
DROP TABLE IF EXISTS orders, products CASCADE;
CREATE TABLE products (
    id    int  PRIMARY KEY,
    name  text NOT NULL,
    stock int  NOT NULL
);
INSERT INTO products (id, name, stock) VALUES (1, 'widget', 5);

-- @A [valor 5]
BEGIN;
SELECT stock FROM products WHERE id = 1 FOR SHARE;

-- @B [valor 5]  compartilhado convive com compartilhado: B não espera
BEGIN;
SELECT stock FROM products WHERE id = 1 FOR SHARE;

-- @B
COMMIT;

-- @C [bloqueia, depois linhas 1]  escrita espera enquanto houver alguém com FOR SHARE
UPDATE products SET stock = stock - 1 WHERE id = 1;

-- @A
COMMIT;

-- @check [valor 4]
SELECT stock FROM products WHERE id = 1;

-- A armadilha: ler com FOR SHARE e depois gravar.
-- @A [valor 4]  A adia a própria detecção de deadlock, para a vítima ser sempre B neste cenário
SET deadlock_timeout = '10s';
BEGIN;
SELECT stock FROM products WHERE id = 1 FOR SHARE;

-- @B [valor 4]
BEGIN;
SELECT stock FROM products WHERE id = 1 FOR SHARE;

-- @A [bloqueia, depois linhas 1]  para gravar, A precisa que B solte o lock compartilhado
UPDATE products SET stock = stock - 1 WHERE id = 1;

-- @B [bloqueia, depois erro 40P01]  B precisa que A solte: ciclo. Depois de deadlock_timeout (1s), B é abortada
UPDATE products SET stock = stock - 1 WHERE id = 1;

-- @B
ROLLBACK;

-- @A
COMMIT;

-- @check [valor 3]  só a escrita de A entrou
SELECT stock FROM products WHERE id = 1;
