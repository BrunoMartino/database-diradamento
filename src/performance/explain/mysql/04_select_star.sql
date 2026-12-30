-- EXPLAIN · MySQL · 04: o custo do SELECT *
--
-- O EXPLAIN do MySQL não tem o width do PostgreSQL. O desperdício aparece
-- de outro jeito: na perda do "Using index". No InnoDB o índice secundário
-- guarda a coluna indexada e a chave primária. Pedindo só isso, o índice
-- responde sozinho; pedindo *, cada linha achada no índice custa mais uma
-- descida na tabela. E Bytes_sent, um contador da sessão, mede o que o
-- servidor de fato enviou ao cliente.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/explain/mysql/04_select_star.sql

-- @A  pedindo id e g: Extra = Using index
EXPLAIN SELECT id, g FROM grades WHERE g = 50;

-- @A  pedindo tudo: o índice acha, a tabela completa
EXPLAIN SELECT * FROM grades WHERE g = 50;

-- @A [valor true]
EXPLAIN FORMAT=JSON INTO @narrow SELECT id, g FROM grades WHERE g = 50;
SELECT JSON_VALUE(@narrow, '$.query_block.table.using_index') AS using_index_select_id_g;

-- @A [valor NULL]
EXPLAIN FORMAT=JSON INTO @wide SELECT * FROM grades WHERE g = 50;
SELECT JSON_VALUE(@wide, '$.query_block.table.using_index') AS using_index_select_star;

-- @A [linhas 100000]  as mesmas 100 mil linhas, pedindo tudo...
SELECT variable_value INTO @sent0 FROM performance_schema.session_status WHERE variable_name = 'Bytes_sent';
SELECT * FROM grades WHERE id <= 100000;

-- @A [linhas 100000]  ...e pedindo só o id
SELECT variable_value INTO @sent1 FROM performance_schema.session_status WHERE variable_name = 'Bytes_sent';
SELECT id FROM grades WHERE id <= 100000;

-- @A [valor > 3]  SELECT * mandou mais de 3 vezes os bytes de SELECT id
SELECT variable_value INTO @sent2 FROM performance_schema.session_status WHERE variable_name = 'Bytes_sent';
SELECT ROUND((@sent1 - @sent0) / (@sent2 - @sent1), 1) AS times_more_bytes,
       @sent1 - @sent0 AS bytes_select_star,
       @sent2 - @sent1 AS bytes_select_id;
