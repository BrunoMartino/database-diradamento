-- VACUUM · MySQL · 00: a tabela grades
--
-- O InnoDB não tem VACUUM: quem recolhe as versões antigas é o purge, um
-- trabalho contínuo de fundo. Os exemplos desta pasta mostram o que ocupa
-- o lugar do vacuum. Eles trabalham numa cópia de 1 milhão de linhas da
-- grades do tema explain (grades_churn), que cada exemplo recria: a grades
-- em si não é alterada. Este arquivo só chama a carga de lá, que não
-- recarrega nada se a tabela já estiver inteira.
--
-- Rodar: tools/run src/performance/vacuum/mysql/00_setup.sql

source src/performance/explain/mysql/00_setup.sql
