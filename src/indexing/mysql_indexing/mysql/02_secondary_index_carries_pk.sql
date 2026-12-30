-- Indexação no MySQL · MySQL · 02: o índice secundário guarda o valor da PK
--
-- Um índice secundário do InnoDB não aponta para a linha: guarda a coluna
-- indexada e, junto, o valor da PK. Duas consequências, medidas aqui:
--   - consulta que pede só a PK e a coluna indexada resolve dentro do
--     secundário ("Using index"): uma descida de árvore;
--   - consulta que pede qualquer outra coluna desce o secundário e depois
--     desce a árvore da PK, uma vez por linha: os "dois saltos".
--
-- A contagem vem de dois contadores globais do InnoDB, lidos antes e depois
-- de cada consulta: descidas em B-tree e páginas pedidas ao buffer pool.
-- Pressupõe 00_setup.sql (myidx_users, 1 milhão de linhas). Uma sessão só.
--
-- Rodar: tools/run src/indexing/mysql_indexing/mysql/02_secondary_index_carries_pk.sql

-- @setup
DROP PROCEDURE IF EXISTS myidx_probe;

-- Roda a consulta 5 vezes e devolve o menor número de descidas de B-tree e de
-- páginas pedidas ao buffer pool numa execução. Os contadores são do servidor
-- inteiro; ficar com a menor das 5 descarta o que outra atividade somar.
-- @setup [bloco]
CREATE PROCEDURE myidx_probe(IN query TEXT)
BEGIN
    DECLARE i INT DEFAULT 0;
    DECLARE descents_before, descents_after, pages_before, pages_after BIGINT;
    DECLARE fewest_descents, fewest_pages BIGINT DEFAULT NULL;
    SET @myidx_query = query;
    PREPARE myidx_stmt FROM @myidx_query;
    WHILE i < 5 DO
        SELECT COUNT INTO descents_before FROM information_schema.INNODB_METRICS
        WHERE NAME = 'adaptive_hash_searches_btree';
        SELECT VARIABLE_VALUE INTO pages_before FROM performance_schema.global_status
        WHERE VARIABLE_NAME = 'Innodb_buffer_pool_read_requests';
        EXECUTE myidx_stmt;
        SELECT COUNT INTO descents_after FROM information_schema.INNODB_METRICS
        WHERE NAME = 'adaptive_hash_searches_btree';
        SELECT VARIABLE_VALUE INTO pages_after FROM performance_schema.global_status
        WHERE VARIABLE_NAME = 'Innodb_buffer_pool_read_requests';
        SET fewest_descents = LEAST(COALESCE(fewest_descents, descents_after - descents_before),
                                    descents_after - descents_before);
        SET fewest_pages = LEAST(COALESCE(fewest_pages, pages_after - pages_before),
                                 pages_after - pages_before);
        SET i = i + 1;
    END WHILE;
    DEALLOCATE PREPARE myidx_stmt;
    SELECT fewest_descents AS tree_descents, fewest_pages AS pages_requested;
END

-- @A [linhas 5]  a descrição de cada índice lista as colunas da chave: os secundários terminam com id
SELECT index_name, stat_name, stat_description
FROM mysql.innodb_index_stats
WHERE database_name = DATABASE() AND table_name = 'myidx_users' AND stat_name LIKE 'n_diff%'
ORDER BY index_name, stat_name;

-- @A [valor 1]  o índice criado só em (email) guarda (email, id)
SELECT COUNT(*) AS email_index_ends_with_pk
FROM mysql.innodb_index_stats
WHERE database_name = DATABASE() AND table_name = 'myidx_users'
  AND index_name = 'myidx_users_email' AND stat_description = 'email,id';

-- @A [valor 2]  e o catálogo do InnoDB conta 2 campos nele
SELECT i.N_FIELDS, i.NAME
FROM information_schema.INNODB_INDEXES AS i
JOIN information_schema.INNODB_TABLES AS t USING (TABLE_ID)
WHERE t.NAME = CONCAT(DATABASE(), '/myidx_users') AND i.NAME = 'myidx_users_email';

-- PK + coluna indexada: o secundário tem tudo.
-- @A [linhas 1]  Extra: Using index
EXPLAIN SELECT id, email FROM myidx_users WHERE email = 'user0500000@example.com';

-- @A [valor true]
EXPLAIN FORMAT=JSON INTO @plan SELECT id, email FROM myidx_users WHERE email = 'user0500000@example.com';
SELECT JSON_EXTRACT(@plan, '$.query_block.table.using_index') AS using_index,
       JSON_UNQUOTE(JSON_EXTRACT(@plan, '$.query_block.table.key')) AS index_used;

-- Uma coluna a mais (name) e o secundário não basta.
-- @A [linhas 1]  Extra vazio: vai buscar a linha
EXPLAIN SELECT id, email, name FROM myidx_users WHERE email = 'user0500000@example.com';

-- @A [valor NULL]
EXPLAIN FORMAT=JSON INTO @plan SELECT id, email, name FROM myidx_users WHERE email = 'user0500000@example.com';
SELECT JSON_EXTRACT(@plan, '$.query_block.table.using_index') AS using_index,
       JSON_UNQUOTE(JSON_EXTRACT(@plan, '$.query_block.table.key')) AS index_used;

-- Os saltos, contados. eq_range_index_dive_limit = 1 faz o otimizador estimar
-- linhas pelas estatísticas em vez de descer o índice para contar (index
-- dive); sem isso cada consulta por igualdade ganharia 2 descidas que não são
-- da execução (último trecho).
-- @A [valor 1]  coberta pelo secundário: 1 descida
SET SESSION eq_range_index_dive_limit = 1;
CALL myidx_probe('SELECT id INTO @v FROM myidx_users WHERE email = ''user0500000@example.com''');

-- @A [valor 2]  pedindo name: 2 descidas, a do secundário e a da PK
CALL myidx_probe('SELECT name INTO @v FROM myidx_users WHERE email = ''user0500000@example.com''');

-- @A [valor 1]  direto pela PK: 1 descida, e a linha inteira já está na folha
CALL myidx_probe('SELECT name INTO @v FROM myidx_users WHERE id = 500000');

-- Um dia inteiro: 2.738 linhas.
-- @A [valor 2738]
SELECT COUNT(*) FROM myidx_users WHERE created_at >= '2024-03-01' AND created_at < '2024-03-02';

-- @A [valor < 10]  coberta: desce uma vez e anda pelas folhas do secundário
CALL myidx_probe('SELECT COUNT(id) INTO @v FROM myidx_users WHERE created_at >= ''2024-03-01'' AND created_at < ''2024-03-02''');

-- @A [valor > 2738]  pedindo name: uma descida na árvore da PK para cada linha
CALL myidx_probe('SELECT COUNT(name) INTO @v FROM myidx_users WHERE created_at >= ''2024-03-01'' AND created_at < ''2024-03-02''');

-- @A [valor 3]  com o padrão do otimizador, a consulta coberta do começo faz 3 descidas: 2 são index dives
SET SESSION eq_range_index_dive_limit = DEFAULT;
CALL myidx_probe('SELECT id INTO @v FROM myidx_users WHERE email = ''user0500000@example.com''');
