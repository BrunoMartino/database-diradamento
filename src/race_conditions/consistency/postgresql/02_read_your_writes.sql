-- Consistência · PostgreSQL · 02: consistência em leitura com um banco só
--
-- A pergunta: se uma transação commitou uma mudança, a transação atual
-- precisa ver isso imediatamente? Com um banco só, a resposta pode ser
-- SIM, e é o que o padrão entrega: em READ COMMITTED, o comando seguinte
-- ao COMMIT de outra sessão já enxerga o dado novo, sem atraso. Quem
-- decide NÃO ver é a própria transação, ao pedir REPEATABLE READ: aí ela
-- fica com a fotografia do início até terminar (ver ../isolation).
--
-- Rodar: tools/run src/race_conditions/consistency/postgresql/02_read_your_writes.sql

-- @setup
DROP TABLE IF EXISTS stock_levels;
CREATE TABLE stock_levels (
    product  text PRIMARY KEY,
    quantity int  NOT NULL CHECK (quantity >= 0)
);
INSERT INTO stock_levels (product, quantity) VALUES ('teclado', 10);

-- @reader [valor 10]  a leitora abre uma transação no nível padrão (READ COMMITTED)
BEGIN;
SELECT quantity FROM stock_levels WHERE product = 'teclado';

-- @writer [linhas 1]  outra sessão vende 3 e commita
UPDATE stock_levels SET quantity = quantity - 3 WHERE product = 'teclado';

-- @reader [valor 7]  o comando seguinte da leitora, na mesma transação, já vê o estoque novo
SELECT quantity FROM stock_levels WHERE product = 'teclado';

-- @reader
COMMIT;

-- @writer [valor 7]  quem escreveu lê a própria escrita
SELECT quantity FROM stock_levels WHERE product = 'teclado';

-- A leitora que pede REPEATABLE READ escolhe não ver.
-- @reader [valor 7]
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT quantity FROM stock_levels WHERE product = 'teclado';

-- @writer [linhas 1]  outra venda de 3, commitada
UPDATE stock_levels SET quantity = quantity - 3 WHERE product = 'teclado';

-- @reader [valor 7]  a leitora continua vendo 7: o dado commitado existe, ela é que não olha
SELECT quantity FROM stock_levels WHERE product = 'teclado';

-- @reader
COMMIT;

-- @reader [valor 4]  transação nova, dado novo
SELECT quantity FROM stock_levels WHERE product = 'teclado';
