-- EXPLAIN ANALYZE · MySQL · 00: a tabela grades
--
-- Os exemplos desta pasta usam a mesma tabela grades do tema explain:
-- 10 milhões de linhas (id, g = nota, name = nome do aluno), chave primária
-- em id, índice em g, nenhum em name. Este arquivo só chama a carga de lá,
-- que não recarrega nada se a tabela já estiver inteira.
--
-- Rodar: tools/run src/performance/explain_analyze/mysql/00_setup.sql

source src/performance/explain/mysql/00_setup.sql
