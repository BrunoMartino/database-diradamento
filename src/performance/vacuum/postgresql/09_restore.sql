-- VACUUM · PostgreSQL · 09: devolve a grades ao estado da carga
--
-- Os exemplos 01 a 07 mudaram notas, deixaram espaço livre e desligaram o
-- autovacuum na tabela. A carga do tema explain percebe que a tabela não
-- está mais inteira e a recria: 10 milhões de linhas, autovacuum ligado.
-- Leva em torno de um minuto.
--
-- Rodar: tools/run src/performance/vacuum/postgresql/09_restore.sql

\ir ../../explain/postgresql/00_setup.sql

SELECT perf_check(reloptions IS NULL, 'grades recarregada, com o autovacuum ligado (sem opções na tabela)')
FROM pg_class WHERE relname = 'grades';
