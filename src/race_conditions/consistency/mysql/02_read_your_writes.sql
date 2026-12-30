-- Consistência · MySQL · 02: consistência em leitura com um banco só
--
-- A pergunta: se uma transação commitou uma mudança, a transação atual
-- precisa ver isso imediatamente? Com um banco só o dado commitado está
-- disponível na hora, mas no MySQL o padrão NÃO o mostra a uma transação
-- já aberta: o nível padrão é REPEATABLE READ, e a transação fica com a
-- fotografia da sua primeira leitura até terminar. Para ver o que os
-- outros commitam durante a transação é preciso pedir READ COMMITTED (ou
-- ler com lock, que sempre lê o dado atual). Fora de transação, cada
-- comando já enxerga o dado mais recente.
--
-- Rodar: tools/run src/race_conditions/consistency/mysql/02_read_your_writes.sql

-- @setup
DROP TABLE IF EXISTS stock_levels;
CREATE TABLE stock_levels (
    product  VARCHAR(50) PRIMARY KEY,
    quantity INT NOT NULL,
    CONSTRAINT stock_levels_quantity_not_negative CHECK (quantity >= 0)
) ENGINE = InnoDB;
INSERT INTO stock_levels (product, quantity) VALUES ('teclado', 10);

-- @reader [valor 10]  a leitora abre uma transação no nível padrão (REPEATABLE READ)
START TRANSACTION;
SELECT quantity FROM stock_levels WHERE product = 'teclado';

-- @writer [linhas 1]  outra sessão vende 3 e commita
UPDATE stock_levels SET quantity = quantity - 3 WHERE product = 'teclado';

-- @writer [valor 7]  quem escreveu lê a própria escrita
SELECT quantity FROM stock_levels WHERE product = 'teclado';

-- @reader [valor 10]  a leitora, na mesma transação, continua vendo 10: o padrão do MySQL não mostra
SELECT quantity FROM stock_levels WHERE product = 'teclado';

-- @reader [valor 7]  a leitura com lock lê o dado atual, mesmo dentro da transação
SELECT quantity FROM stock_levels WHERE product = 'teclado' FOR SHARE;

-- @reader
COMMIT;

-- A leitora que pede READ COMMITTED vê cada commit no comando seguinte.
-- @reader [valor 7]
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
START TRANSACTION;
SELECT quantity FROM stock_levels WHERE product = 'teclado';

-- @writer [linhas 1]  outra venda de 3, commitada
UPDATE stock_levels SET quantity = quantity - 3 WHERE product = 'teclado';

-- @reader [valor 4]  o comando seguinte da leitora já vê o estoque novo
SELECT quantity FROM stock_levels WHERE product = 'teclado';

-- @reader
COMMIT;
