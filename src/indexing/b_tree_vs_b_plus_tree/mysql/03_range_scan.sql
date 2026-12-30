-- B-tree vs. B+ tree · MySQL · 03: range anda pelas folhas
--
-- 5.000 chaves pedidas como faixa e como 5.000 buscas pontuais. O contador
-- de sessão Handler_read_key conta as descidas pela árvore; Handler_read_next,
-- os avanços para a entrada seguinte do índice. O contador global
-- Innodb_buffer_pool_read_requests conta as páginas pedidas ao buffer pool
-- (é do servidor inteiro: rode sem outra carga no banco).
-- Pressupõe 00_setup.sql.
--
-- Rodar: tools/run src/indexing/b_tree_vs_b_plus_tree/mysql/03_range_scan.sql

-- @A  o plano da faixa: range no índice secundário, sem ir à tabela (Using index)
EXPLAIN SELECT COUNT(k) FROM bpt_1m WHERE k BETWEEN 500001 AND 505000;

-- @A [valor 5000]  faixa de 5.000 chaves vizinhas
SELECT VARIABLE_VALUE INTO @before FROM performance_schema.global_status
WHERE VARIABLE_NAME = 'Innodb_buffer_pool_read_requests';
FLUSH STATUS;
SELECT COUNT(k) FROM bpt_1m WHERE k BETWEEN 500001 AND 505000;

-- @A [valor 1]  a faixa desceu a árvore uma vez (Handler_read_key) e avançou 5.000 vezes (Handler_read_next)
SELECT MAX(CASE WHEN VARIABLE_NAME = 'Handler_read_key' THEN VARIABLE_VALUE END) AS descents,
       MAX(CASE WHEN VARIABLE_NAME = 'Handler_read_next' THEN VARIABLE_VALUE END) AS next_entry_reads
FROM performance_schema.session_status
WHERE VARIABLE_NAME IN ('Handler_read_key', 'Handler_read_next');

-- @A [valor < 200]  páginas pedidas ao buffer pool pela faixa
SELECT VARIABLE_VALUE - @before AS page_requests FROM performance_schema.global_status
WHERE VARIABLE_NAME = 'Innodb_buffer_pool_read_requests';

-- @A [valor 5000]  as mesmas 5.000 chaves, uma busca por vez (um join que procura cada chave no índice)
SET SESSION cte_max_recursion_depth = 10000;
SELECT VARIABLE_VALUE INTO @before FROM performance_schema.global_status
WHERE VARIABLE_NAME = 'Innodb_buffer_pool_read_requests';
FLUSH STATUS;
WITH RECURSIVE s (n) AS (SELECT 500001 UNION ALL SELECT n + 1 FROM s WHERE n < 505000)
SELECT COUNT(t.k) FROM s JOIN bpt_1m t FORCE INDEX (bpt_1m_k) ON t.k = s.n;

-- @A [valor >= 5000]  5.000 descidas da raiz até a folha
SELECT MAX(CASE WHEN VARIABLE_NAME = 'Handler_read_key' THEN VARIABLE_VALUE END) AS descents,
       MAX(CASE WHEN VARIABLE_NAME = 'Handler_read_next' THEN VARIABLE_VALUE END) AS next_entry_reads
FROM performance_schema.session_status
WHERE VARIABLE_NAME IN ('Handler_read_key', 'Handler_read_next');

-- @A [valor > 10000]  páginas pedidas ao buffer pool pelas 5.000 buscas
SELECT VARIABLE_VALUE - @before AS page_requests FROM performance_schema.global_status
WHERE VARIABLE_NAME = 'Innodb_buffer_pool_read_requests';

-- @A [valor 10]  lista IN com 10 chaves vizinhas: o MySQL também desce uma vez por valor
FLUSH STATUS;
SELECT COUNT(k) FROM bpt_1m WHERE k IN (500001, 500002, 500003, 500004, 500005, 500006, 500007, 500008, 500009, 500010);

-- @A [valor 10]
SELECT VARIABLE_VALUE AS descents FROM performance_schema.session_status WHERE VARIABLE_NAME = 'Handler_read_key';
