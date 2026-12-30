-- EXPLAIN · PostgreSQL · 03: width e o custo do SELECT *
--
-- width é a largura média da linha que o nó devolve, em bytes. Muda com as
-- colunas pedidas, e é o que a aplicação vai receber multiplicado pelo
-- número de linhas. SELECT * para usar uma coluna só é desperdício.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain/postgresql/03_width.sql

SET jit = off;  -- só para as linhas de JIT não entrarem no plano; custo, linhas e largura não mudam

EXPLAIN SELECT id   FROM grades;   -- int: 4 bytes
EXPLAIN SELECT g    FROM grades;   -- double precision: 8 bytes
EXPLAIN SELECT name FROM grades;   -- texto de 18 caracteres: 19 bytes em média
EXPLAIN SELECT *    FROM grades;   -- 4 + 8 + 19 = 31

SELECT perf_check((perf_plan('SELECT id FROM grades')   -> 'Plan' ->> 'Plan Width')::int = 4
              AND (perf_plan('SELECT g FROM grades')    -> 'Plan' ->> 'Plan Width')::int = 8
              AND (perf_plan('SELECT name FROM grades') -> 'Plan' ->> 'Plan Width')::int = 19
              AND (perf_plan('SELECT * FROM grades')    -> 'Plan' ->> 'Plan Width')::int = 31,
                  'width: id 4, g 8, name 19, tudo junto 31');

-- A estimativa bate com o tamanho real das colunas (medido em 100 mil linhas).
SELECT avg(pg_column_size(id))::numeric(5, 1)   AS id_bytes,
       avg(pg_column_size(g))::numeric(5, 1)    AS g_bytes,
       avg(pg_column_size(name))::numeric(5, 1) AS name_bytes
FROM grades WHERE id <= 100000;

-- O que chega ao cliente: bytes entregues para 1 milhão de linhas, pedindo
-- tudo e pedindo só o id (wc -c conta o que o psql recebeu).
\echo 'bytes de SELECT * para 1 milhão de linhas:'
\copy (SELECT * FROM grades WHERE id <= 1000000) TO PROGRAM 'wc -c'
\echo 'bytes de SELECT id para 1 milhão de linhas:'
\copy (SELECT id FROM grades WHERE id <= 1000000) TO PROGRAM 'wc -c'
