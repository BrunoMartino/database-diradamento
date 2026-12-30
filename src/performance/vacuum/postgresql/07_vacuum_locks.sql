-- VACUUM · PostgreSQL · 07: o lock do VACUUM e o do VACUUM FULL
--
-- VACUUM comum convive com leitura e escrita: passa mesmo com outra
-- transação escrevendo na tabela. VACUUM FULL pede ACCESS EXCLUSIVE, o
-- lock que conflita com tudo: espera qualquer transação que tenha tocado
-- na tabela e, enquanto espera na fila, bloqueia até SELECT de quem chega
-- depois.
--
-- Rodar: tools/run src/performance/vacuum/postgresql/07_vacuum_locks.sql

-- @setup
DROP TABLE IF EXISTS vacuum_lock_demo;
CREATE TABLE vacuum_lock_demo (id int PRIMARY KEY, n int NOT NULL);
INSERT INTO vacuum_lock_demo SELECT i, 0 FROM generate_series(1, 1000) AS i;

-- @A [linhas 1]  A escreve na tabela e deixa a transação aberta
BEGIN;
UPDATE vacuum_lock_demo SET n = n + 1 WHERE id = 1;

-- @B  VACUUM comum passa, com a transação de A aberta
VACUUM vacuum_lock_demo;

-- @B [bloqueia]  VACUUM FULL não: fica esperando A
VACUUM FULL vacuum_lock_demo;

-- @C [bloqueia, depois valor 1000]  e um SELECT que chega agora entra na fila atrás do VACUUM FULL
SELECT count(*) FROM vacuum_lock_demo;

-- @A  A termina: o VACUUM FULL roda e, depois dele, o SELECT
COMMIT;

-- @setup
DROP TABLE vacuum_lock_demo;
