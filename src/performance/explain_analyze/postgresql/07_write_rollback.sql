-- EXPLAIN ANALYZE · PostgreSQL · 07: em escrita, BEGIN ... ROLLBACK
--
-- EXPLAIN ANALYZE executa a query de verdade: em UPDATE, DELETE e INSERT,
-- os dados mudam. Para medir sem gravar, a escrita vai dentro de uma
-- transação desfeita no fim. O ROLLBACK desfaz o dado, não o trabalho: as
-- linhas ficam travadas até ele, e as versões descartadas ficam na tabela
-- como linhas mortas até o próximo vacuum.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain_analyze/postgresql/07_write_rollback.sql

-- @A  o tamanho da tabela antes, em páginas de 8 kB
SELECT pg_relation_size('grades') / 8192 AS pages;

-- @A [valor 44]  a nota do id 1 antes
SELECT g::int AS grade FROM grades WHERE id = 1;

-- @A  o UPDATE roda de verdade, dentro da transação
BEGIN;
EXPLAIN ANALYZE UPDATE grades SET g = g + 1 WHERE id <= 1000;

-- @A [valor 45]  dentro da transação a nota mudou
SELECT g::int AS grade FROM grades WHERE id = 1;

-- @B [bloqueia, depois valor 44]  outra sessão que queira a mesma linha espera o ROLLBACK
BEGIN;
SELECT g::int AS grade FROM grades WHERE id = 1 FOR UPDATE;

-- @A  desfaz
ROLLBACK;

-- @B
ROLLBACK;

-- @A [valor 44]  a nota voltou
SELECT g::int AS grade FROM grades WHERE id = 1;

-- @A  o tamanho depois: na primeira vez a tabela cresce para abrigar as 1000 versões novas
SELECT pg_relation_size('grades') / 8192 AS pages;

-- @A [valor >= 1000]  e as 1000 versões descartadas continuam lá, como linhas mortas
SELECT pg_stat_force_next_flush();
SELECT n_dead_tup FROM pg_stat_user_tables WHERE relname = 'grades';

-- @A [valor 0]  até o vacuum recolher
VACUUM grades;
SELECT pg_stat_force_next_flush();
SELECT n_dead_tup FROM pg_stat_user_tables WHERE relname = 'grades';
