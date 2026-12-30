-- Serializable · PostgreSQL · 02: 20 transações concorrentes, resultado de fila única
--
-- Dez linhas, cinco com aa e cinco com bb. 20 conexões rodam ao mesmo
-- tempo, em SERIALIZABLE, uma transação que sorteia a direção: trocar todo
-- aa por bb ou todo bb por aa. Em qualquer ordem serial, depois da
-- primeira troca a tabela fica com um valor só e assim permanece. É o que
-- se confere no fim: um valor só. O preço aparece na contagem: parte das
-- transações termina com 40001 e teria de ser repetida pela aplicação.
--
-- Rodar: tools/run src/race_conditions/serializable/postgresql/02_parallel_swap.sql

-- @setup
DROP TABLE IF EXISTS swap_rows;
CREATE TABLE swap_rows (
    id  int  PRIMARY KEY,
    val text NOT NULL
);
INSERT INTO swap_rows (id, val)
SELECT n, CASE WHEN n <= 5 THEN 'aa' ELSE 'bb' END FROM generate_series(1, 10) AS n;
CREATE OR REPLACE FUNCTION swap_step() RETURNS text AS $$
DECLARE
    v_from text := CASE WHEN random() < 0.5 THEN 'aa' ELSE 'bb' END;
    v_to   text;
BEGIN
    v_to := CASE v_from WHEN 'aa' THEN 'bb' ELSE 'aa' END;
    PERFORM count(*) FROM swap_rows WHERE val = v_from;  -- a aplicação lê...
    PERFORM pg_sleep(0.05);                              -- ...trabalha...
    UPDATE swap_rows SET val = v_to WHERE val = v_from;  -- ...e grava
    RETURN v_from || ' -> ' || v_to;
END;
$$ LANGUAGE plpgsql;

-- @paralelo 20 [ok >0, erro 40001]  ninguém entra em fila; quem quebraria a ordem serial é abortado
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT swap_step();
COMMIT;

-- @check [valor 1]  um valor só na tabela, como em qualquer execução uma depois da outra
SELECT count(DISTINCT val) FROM swap_rows;
