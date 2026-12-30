-- Serializable · MySQL · 02: 20 transações concorrentes, resultado de fila única
--
-- Dez linhas, cinco com aa e cinco com bb. 20 conexões rodam ao mesmo
-- tempo, em SERIALIZABLE, uma transação que sorteia a direção: lê quantas
-- linhas vai trocar, trabalha 50 ms e troca todo aa por bb ou todo bb por
-- aa. Em qualquer ordem serial, depois da primeira troca a tabela fica com
-- um valor só e assim permanece. É o que se confere no fim: um valor só.
-- O preço aparece na contagem: a leitura de todas trava as linhas em modo
-- compartilhado, e a maior parte das transações termina em deadlock
-- (1213) e teria de ser repetida pela aplicação.
--
-- Rodar: tools/run src/race_conditions/serializable/mysql/02_parallel_swap.sql

-- @setup
DROP TABLE IF EXISTS swap_rows;
CREATE TABLE swap_rows (
    id  INT PRIMARY KEY,
    val VARCHAR(10) NOT NULL
) ENGINE = InnoDB;
INSERT INTO swap_rows (id, val) VALUES
    (1, 'aa'), (2, 'aa'), (3, 'aa'), (4, 'aa'), (5, 'aa'),
    (6, 'bb'), (7, 'bb'), (8, 'bb'), (9, 'bb'), (10, 'bb');
DROP PROCEDURE IF EXISTS swap_step;

-- @setup [bloco]
CREATE PROCEDURE swap_step()
BEGIN
    DECLARE v_from  VARCHAR(10) DEFAULT IF(RAND() < 0.5, 'aa', 'bb');
    DECLARE v_to    VARCHAR(10);
    DECLARE v_count INT;
    SET v_to = IF(v_from = 'aa', 'bb', 'aa');
    SELECT count(*) INTO v_count FROM swap_rows WHERE val = v_from;  -- a aplicação lê...
    DO SLEEP(0.05);                                                  -- ...trabalha...
    UPDATE swap_rows SET val = v_to WHERE val = v_from;              -- ...e grava
    SELECT CONCAT(v_from, ' -> ', v_to) AS step;
END

-- @paralelo 20 [ok >0, erro 1213]  as leituras passam juntas; na hora de gravar, quase todas caem em deadlock
SET SESSION TRANSACTION ISOLATION LEVEL SERIALIZABLE;
START TRANSACTION;
CALL swap_step();
COMMIT;

-- @check [valor 1]  um valor só na tabela, como em qualquer execução uma depois da outra
SELECT count(DISTINCT val) FROM swap_rows;
