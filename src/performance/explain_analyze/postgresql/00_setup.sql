-- EXPLAIN ANALYZE · PostgreSQL · 00: a tabela grades
--
-- Os exemplos desta pasta usam a mesma tabela grades do tema explain:
-- 10 milhões de linhas (id, g = nota, name = nome do aluno), índice em id
-- e em g, nenhum em name. Este arquivo só chama a carga de lá, que não
-- recarrega nada se a tabela já estiver inteira.
--
-- Rodar: tools/run src/performance/explain_analyze/postgresql/00_setup.sql

\ir ../../explain/postgresql/00_setup.sql
