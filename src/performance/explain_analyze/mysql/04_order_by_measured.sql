-- EXPLAIN ANALYZE · MySQL · 04: ORDER BY, agora medido (Experimento 3)
--
-- O EXPLAIN ANALYZE do MySQL não tem a linha "Sort Method" do PostgreSQL.
-- O que diz se a ordenação foi para disco são os contadores da sessão:
--   Sort_merge_passes   passadas de merge em arquivo temporário; acima de
--                       zero, a ordenação não coube no sort_buffer_size
--   Sort_rows           linhas que saíram da ordenação
-- A ordenação completa das 10 milhões de linhas leva dezenas de segundos.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain_analyze/mysql/04_order_by_measured.sql

SELECT @@sort_buffer_size AS sort_buffer_size;

-- Ordena as 10 milhões de linhas: vai para disco.
FLUSH STATUS;
EXPLAIN ANALYZE SELECT * FROM grades ORDER BY name;
SELECT variable_name, variable_value FROM performance_schema.session_status
WHERE variable_name IN ('Sort_merge_passes', 'Sort_rows');
SELECT perf_check((SELECT variable_value FROM performance_schema.session_status WHERE variable_name = 'Sort_merge_passes') > 0
                  AND (SELECT variable_value FROM performance_schema.session_status WHERE variable_name = 'Sort_rows') = 10000000,
                  'ORDER BY name: 10 milhões de linhas ordenadas, com passadas de merge em disco') AS checked;

-- LIMIT 10: ainda lê tudo, mas guarda só os 10 melhores em memória.
FLUSH STATUS;
EXPLAIN ANALYZE SELECT * FROM grades ORDER BY name LIMIT 10;
SELECT variable_name, variable_value FROM performance_schema.session_status
WHERE variable_name IN ('Handler_read_rnd_next', 'Sort_merge_passes', 'Sort_rows');
SELECT perf_check((SELECT variable_value FROM performance_schema.session_status WHERE variable_name = 'Sort_merge_passes') = 0
                  AND (SELECT variable_value FROM performance_schema.session_status WHERE variable_name = 'Sort_rows') = 10
                  AND (SELECT variable_value FROM performance_schema.session_status WHERE variable_name = 'Handler_read_rnd_next') >= 10000000,
                  'ORDER BY name LIMIT 10: nenhuma passada em disco, 10 linhas ordenadas, 10 milhões lidas') AS checked;

-- Com índice não há ordenação: 10 linhas lidas do índice de g.
FLUSH STATUS;
EXPLAIN ANALYZE SELECT * FROM grades ORDER BY g LIMIT 10;
SELECT perf_check((SELECT variable_value FROM performance_schema.session_status WHERE variable_name = 'Sort_rows') = 0
                  AND (SELECT variable_value FROM performance_schema.session_status WHERE variable_name = 'Handler_read_rnd_next') = 0,
                  'ORDER BY g LIMIT 10: nenhuma ordenação e nenhuma varredura de tabela') AS checked;
