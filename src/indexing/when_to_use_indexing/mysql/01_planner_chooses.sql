-- Quando usar índice · MySQL · 01: índice não é ordem, é oferta (com uma ressalva)
--
-- A tabela wi_t tem um índice em f1 e outro em f2. Conforme a seletividade,
-- o otimizador combina os dois (index_merge), usa um só e filtra o resto, ou
-- ignora os índices e varre a tabela (type = ALL).
--
-- A ressalva medida aqui: para igualdade com constante (f1 = 0), o MySQL 8.4
-- ficou com o índice mesmo com o valor ocupando 75% da tabela, e esse plano
-- foi mais lento que o full scan. A oferta só foi recusada para faixa e IN.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/indexing/when_to_use_indexing/mysql/01_planner_chooses.sql

source src/indexing/when_to_use_indexing/mysql/_helpers.sql

SELECT '== 1. f1 = 1 (5%) AND f2 = 4 (5%): sozinhos devolvem 50.000 linhas cada, juntos 2.500 ==' AS '';
EXPLAIN FORMAT=TREE SELECT * FROM wi_t WHERE f1 = 1 AND f2 = 4;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM wi_t WHERE f1 = 1 AND f2 = 4;
CALL wi_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'index_merge'
              AND JSON_VALUE(@plan, '$.query_block.table.key') LIKE 'intersect(%wi_t_f1_idx%'
              AND JSON_VALUE(@plan, '$.query_block.table.key') LIKE 'intersect(%wi_t_f2_idx%',
              'caso 1: os dois índices entram, combinados por index_merge (intersect)');

SELECT '== 2. f1 = 99 (3 linhas) AND f2 = 4 (5%): um lado já é minúsculo ==' AS '';
EXPLAIN FORMAT=TREE SELECT * FROM wi_t WHERE f1 = 99 AND f2 = 4;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM wi_t WHERE f1 = 99 AND f2 = 4;
CALL wi_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'ref'
              AND JSON_VALUE(@plan, '$.query_block.table.key') = 'wi_t_f1_idx',
              'caso 2: só o índice de f1 (ref); f2 = 4 vira filtro na linha, e o índice de f2 é ignorado');

SELECT '== 3. faixa que cobre quase tudo (f1 <= 5) e IN (0, 1): 80% a 99,99% da tabela ==' AS '';
EXPLAIN FORMAT=TREE SELECT * FROM wi_t WHERE f1 <= 5;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM wi_t WHERE f1 <= 5;
CALL wi_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'ALL'
              AND JSON_VALUE(@plan, '$.query_block.table.key') IS NULL,
              'caso 3 (faixa): full scan (ALL); o índice de f1 aparece em possible_keys e é recusado');
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM wi_t WHERE f1 IN (0, 1);
CALL wi_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'ALL',
              'caso 3 (IN com dois valores, 80% da tabela): full scan também');

SELECT '== 4. igualdade com o valor dominante (f1 = 0, 75% da tabela): o índice é usado mesmo assim ==' AS '';
EXPLAIN SELECT * FROM wi_t WHERE f1 = 0;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM wi_t WHERE f1 = 0;
CALL wi_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'ref'
              AND JSON_VALUE(@plan, '$.query_block.table.key') = 'wi_t_f1_idx',
              'f1 = 0: o otimizador escolhe o índice (ref) para 749.997 linhas de 1.000.000');
SET @idx_cost = JSON_VALUE(@plan, '$.query_block.cost_info.query_cost');
SET @idx_rows = JSON_VALUE(@plan, '$.query_block.table.rows_examined_per_scan');
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM wi_t IGNORE INDEX (wi_t_f1_idx) WHERE f1 = 0;
SET @scan_cost = JSON_VALUE(@plan, '$.query_block.cost_info.query_cost');
-- COUNT(payload) obriga a ler a linha inteira, como o SELECT *, sem mandar 750.000 linhas para o cliente.
CALL wi_time('SELECT COUNT(payload) INTO @wi_sink FROM wi_t WHERE f1 = 0');
SET @idx_ms = @wi_ms;
CALL wi_time('SELECT COUNT(payload) INTO @wi_sink FROM wi_t IGNORE INDEX (wi_t_f1_idx) WHERE f1 = 0');
SET @scan_ms = @wi_ms;
SELECT 'pelo índice (plano escolhido)' AS plano, @idx_cost AS custo_estimado, @idx_rows AS linhas_estimadas, @idx_ms AS ms_mediana_de_3
UNION ALL
SELECT 'full scan (IGNORE INDEX)', @scan_cost, NULL, @scan_ms;
CALL wi_check(CAST(@idx_cost AS DECIMAL(20, 2)) < CAST(@scan_cost AS DECIMAL(20, 2)),
              'o otimizador estimou o plano com índice mais barato que o full scan');
CALL wi_check(CAST(@idx_rows AS UNSIGNED) < 600000,
              'a estimativa de linhas ficou perto da metade da tabela; o real é 749.997');

SELECT '== 5. f1 = 99 OR f2 = 4: com OR o resultado cresce, e cada lado precisa ser buscado ==' AS '';
EXPLAIN FORMAT=TREE SELECT * FROM wi_t WHERE f1 = 99 OR f2 = 4;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM wi_t WHERE f1 = 99 OR f2 = 4;
CALL wi_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'index_merge'
              AND JSON_VALUE(@plan, '$.query_block.table.key') LIKE 'union(%',
              'OR: os dois índices entram, unidos por index_merge (union)');
