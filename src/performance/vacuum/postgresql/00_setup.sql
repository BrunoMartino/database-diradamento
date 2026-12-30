-- VACUUM · PostgreSQL · 00: a tabela grades
--
-- Os exemplos desta pasta usam a mesma tabela grades do tema explain:
-- 10 milhões de linhas (id, g = nota, name = nome do aluno), índice em id
-- e em g. Este arquivo só chama a carga de lá, que não recarrega nada se a
-- tabela já estiver inteira.
--
-- Os exemplos 01 a 06 alteram a tabela (notas, linhas mortas, espaço
-- livre) e foram medidos nessa ordem; o 09 a devolve ao estado da carga.
--
-- Rodar: tools/run src/performance/vacuum/postgresql/00_setup.sql

\ir ../../explain/postgresql/00_setup.sql
