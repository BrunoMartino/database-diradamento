-- EXPLAIN ANALYZE · MySQL · 05: em escrita, o MySQL não grava
--
-- Diferença para o PostgreSQL, medida no MySQL 8.4: EXPLAIN ANALYZE em
-- escrita não altera os dados.
--   UPDATE ou DELETE de uma tabela só: nem mede. A resposta é
--     "<not executable by iterator executor>".
--   UPDATE com join e INSERT ... SELECT: mede a parte de leitura e não
--     aplica a escrita.
-- A regra de envolver em transação e desfazer continua valendo: custa
-- nada, e é o que protege o dado no PostgreSQL e em qualquer versão.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain_analyze/mysql/05_write_is_not_executed.sql

-- @A [valor 44]  a nota do id 1 antes
SELECT CAST(g AS SIGNED) AS grade FROM grades WHERE id = 1;

-- @A [linhas 1]  UPDATE de uma tabela: não é medido, a resposta é "<not executable by iterator executor>"
START TRANSACTION;
EXPLAIN ANALYZE UPDATE grades SET g = g + 1 WHERE id <= 1000;

-- @A [valor 44]  e nada mudou, mesmo dentro da transação
SELECT CAST(g AS SIGNED) AS grade FROM grades WHERE id = 1;

-- @A  UPDATE com join: a leitura das 1000 linhas é medida (rows=1000)...
EXPLAIN ANALYZE UPDATE grades JOIN (SELECT 1 AS one) AS forced_join SET g = g + 1 WHERE id <= 1000;

-- @A [valor 44]  ...mas a escrita não é aplicada
SELECT CAST(g AS SIGNED) AS grade FROM grades WHERE id = 1;

-- @A  INSERT ... SELECT: mesma coisa
EXPLAIN ANALYZE INSERT INTO grades SELECT id + 20000000, g, name FROM grades WHERE id <= 1000;

-- @A [valor 0]
SELECT COUNT(*) FROM grades WHERE id > 20000000;

-- @A  a transação termina desfeita, como manda a regra
ROLLBACK;

-- @A [valor 1000]  para medir uma escrita de verdade, o caminho é o EXPLAIN (sem ANALYZE): estimativa de linhas
EXPLAIN FORMAT=JSON INTO @plan UPDATE grades SET g = g + 1 WHERE id <= 1000;
SELECT JSON_VALUE(@plan, '$.query_block.table.rows_examined_per_scan') AS estimated_rows;
