-- Consistência · MySQL · 01: consistência em dados, garantida por constraints
--
-- A regra de negócio que cabe numa constraint fica no banco: chave
-- primária, UNIQUE, chave estrangeira, CHECK e NOT NULL recusam o estado
-- inválido na hora, venha de onde vier. Cada tentativa abaixo devolve um
-- errno próprio, que a aplicação trata. A integridade referencial vale
-- também contra transações concorrentes: um pedido inserido enquanto outra
-- transação apaga o cliente fica esperando e, se o cliente some, é
-- recusado.
--
-- Rodar: tools/run src/race_conditions/consistency/mysql/01_constraints.sql

-- @setup
DROP TABLE IF EXISTS shop_orders;
DROP TABLE IF EXISTS shop_customers;
CREATE TABLE shop_customers (
    id    INT PRIMARY KEY,
    email VARCHAR(100) NOT NULL UNIQUE
) ENGINE = InnoDB;
CREATE TABLE shop_orders (
    id          INT PRIMARY KEY,
    customer_id INT NOT NULL,
    quantity    INT NOT NULL,
    total_cents INT NOT NULL,
    CONSTRAINT shop_orders_customer FOREIGN KEY (customer_id) REFERENCES shop_customers (id),
    CONSTRAINT shop_orders_quantity_positive CHECK (quantity > 0),
    CONSTRAINT shop_orders_total_not_negative CHECK (total_cents >= 0)
) ENGINE = InnoDB;
INSERT INTO shop_customers (id, email) VALUES (1, 'ana@example.com'), (2, 'bia@example.com');
INSERT INTO shop_orders (id, customer_id, quantity, total_cents) VALUES (10, 1, 2, 5000);

-- @app [erro 1062]  chave primária: dois clientes com o mesmo id
INSERT INTO shop_customers (id, email) VALUES (1, 'outra@example.com');

-- @app [erro 1062]  UNIQUE: dois clientes com o mesmo e-mail
INSERT INTO shop_customers (id, email) VALUES (3, 'ana@example.com');

-- @app [erro 1048]  NOT NULL: cliente sem e-mail
INSERT INTO shop_customers (id, email) VALUES (3, NULL);

-- @app [erro 1452]  chave estrangeira: pedido de um cliente que não existe
INSERT INTO shop_orders (id, customer_id, quantity, total_cents) VALUES (11, 99, 1, 1000);

-- @app [erro 1451]  chave estrangeira, no outro sentido: apagar um cliente que tem pedido
DELETE FROM shop_customers WHERE id = 1;

-- @app [erro 3819]  CHECK: pedido com quantidade zero
INSERT INTO shop_orders (id, customer_id, quantity, total_cents) VALUES (11, 1, 0, 1000);

-- @app [erro 3819]  CHECK também vale para UPDATE: total negativo
UPDATE shop_orders SET total_cents = -1 WHERE id = 10;

-- @check [valor 1]  depois de sete tentativas inválidas, o banco continua com o único pedido válido
SELECT count(*) FROM shop_orders;

-- A chave estrangeira sob concorrência: bia não tem pedidos e está sendo apagada.
-- @A [linhas 1]  A apaga o cliente 2 e não commita
START TRANSACTION;
DELETE FROM shop_customers WHERE id = 2;

-- @B [bloqueia, depois erro 1452]  B insere um pedido para o cliente 2: espera A decidir
INSERT INTO shop_orders (id, customer_id, quantity, total_cents) VALUES (12, 2, 1, 1000);

-- @A  A confirma: o cliente não existe mais, o pedido de B é recusado
COMMIT;

-- @check [valor 0]  nenhum pedido órfão
SELECT count(*) FROM shop_orders o WHERE NOT EXISTS (SELECT 1 FROM shop_customers c WHERE c.id = o.customer_id);
