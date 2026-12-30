-- SELECT FOR UPDATE · MySQL · 03: FOR SHARE
--
-- FOR SHARE é o lock compartilhado (a sintaxe antiga, LOCK IN SHARE MODE,
-- continua aceita no 8.4): vários leitores seguram a linha ao mesmo tempo,
-- e quem quer escrever espera todos. Serve para "ninguém mexe nisto
-- enquanto eu uso", não para "vou alterar": duas transações que pegam
-- FOR SHARE e depois tentam gravar esperam uma pela outra, e o InnoDB
-- aborta uma com deadlock (1213), na hora.
--
-- Rodar: tools/run src/race_conditions/select_for_update/mysql/03_for_share.sql

-- @setup
DROP TABLE IF EXISTS orders;
DROP TABLE IF EXISTS products;
CREATE TABLE products (
    id    INT PRIMARY KEY,
    name  VARCHAR(50) NOT NULL,
    stock INT NOT NULL
) ENGINE = InnoDB;
INSERT INTO products (id, name, stock) VALUES (1, 'widget', 5);

-- @A [valor 5]
START TRANSACTION;
SELECT stock FROM products WHERE id = 1 FOR SHARE;

-- @B [valor 5]  compartilhado convive com compartilhado: B não espera
START TRANSACTION;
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
-- @A [valor 4]
START TRANSACTION;
SELECT stock FROM products WHERE id = 1 FOR SHARE;

-- @B [valor 4]
START TRANSACTION;
SELECT stock FROM products WHERE id = 1 FOR SHARE;

-- @A [bloqueia, depois linhas 1]  para gravar, A precisa que B solte o lock compartilhado
UPDATE products SET stock = stock - 1 WHERE id = 1;

-- @B [erro 1213]  B precisa que A solte: ciclo. O InnoDB detecta na hora e aborta B
UPDATE products SET stock = stock - 1 WHERE id = 1;

-- @A
COMMIT;

-- @check [valor 3]  só a escrita de A entrou
SELECT stock FROM products WHERE id = 1;
