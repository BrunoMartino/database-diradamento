-- Índices compostos · MySQL · 02: a tabela "o índice atende?", linha por linha
--
-- Com o índice (customer_id, status, created_at), cada combinação de filtro
-- recebe um plano. O que decide é se as colunas filtradas formam um prefixo à
-- esquerda da chave. No EXPLAIN do MySQL, key_len diz quantos bytes da chave
-- foram usados para delimitar o trecho: 4 = só customer_id; 46 = customer_id
-- e status; 51 = as três colunas.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/indexing/composite_indexes/mysql/02_leftmost_prefix.sql

source src/indexing/composite_indexes/mysql/_helpers.sql
CALL ci_drop_indexes('ci_orders');
ALTER TABLE ci_orders ADD INDEX ci_orders_customer_status_created_idx (customer_id, status, created_at);
ANALYZE TABLE ci_orders;

SELECT '== 1. customer_id: prefixo ==' AS '';
EXPLAIN SELECT * FROM ci_orders WHERE customer_id = 42;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM ci_orders WHERE customer_id = 42;
CALL ci_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'ref'
              AND JSON_VALUE(@plan, '$.query_block.table.key_length') = '4',
              '1: atende (ref, key_len 4): customer_id delimita o trecho');

SELECT '== 2. customer_id + status: prefixo ==' AS '';
EXPLAIN SELECT * FROM ci_orders WHERE customer_id = 42 AND status = 'paid';
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM ci_orders WHERE customer_id = 42 AND status = 'paid';
CALL ci_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'ref'
              AND JSON_VALUE(@plan, '$.query_block.table.key_length') = '46',
              '2: atende (ref, key_len 46): as duas colunas delimitam o trecho');

SELECT '== 3. customer_id + status + created_at: a chave inteira (faixa e ORDER BY) ==' AS '';
EXPLAIN SELECT * FROM ci_orders
WHERE customer_id = 42 AND status = 'paid' AND created_at >= '2026-06-01' ORDER BY created_at;
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM ci_orders
WHERE customer_id = 42 AND status = 'paid' AND created_at >= '2026-06-01' ORDER BY created_at;
CALL ci_check(JSON_VALUE(@plan, '$.query_block.ordering_operation.table.access_type') = 'range'
              AND JSON_VALUE(@plan, '$.query_block.ordering_operation.table.key_length') = '51'
              AND JSON_VALUE(@plan, '$.query_block.ordering_operation.using_filesort') = 'false',
              '3: atende (range, key_len 51): a faixa em created_at delimita o trecho e o ORDER BY sai sem filesort');

SELECT '== 4. customer_id + created_at, sem status (cliente grande, 100.050 pedidos) ==' AS '';
EXPLAIN SELECT * FROM ci_orders WHERE customer_id = 0 AND created_at >= '2026-12-31';
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM ci_orders WHERE customer_id = 0 AND created_at >= '2026-12-31';
CALL ci_check(JSON_VALUE(@plan, '$.query_block.table.key_length') = '4'
              AND JSON_VALUE(@plan, '$.query_block.table.index_condition') LIKE '%created_at%',
              '4: atende em parte (key_len 4): só customer_id delimita; created_at é conferido em cada entrada (Using index condition)');
-- Quantas entradas o trecho tem: com o status (chave inteira) e sem ele. O
-- index condition pushdown confere created_at dentro do InnoDB, e o que ele
-- descarta não aparece nos contadores do servidor; desligado só nesta medição,
-- cada entrada percorrida passa a ser contada.
CALL ci_reads('SELECT COUNT(total) INTO @ci_sink FROM ci_orders
               WHERE customer_id = 0 AND status = ''paid'' AND created_at >= ''2026-12-31''');
SET @reads_full = @ci_reads;
SET optimizer_switch = 'index_condition_pushdown=off';
CALL ci_reads('SELECT COUNT(total) INTO @ci_sink FROM ci_orders
               WHERE customer_id = 0 AND created_at >= ''2026-12-31''');
SET @reads_gap = @ci_reads;
SET optimizer_switch = 'index_condition_pushdown=on';
SELECT @reads_full AS entradas_lidas_com_status, @reads_gap AS entradas_lidas_sem_status;
CALL ci_check(@reads_gap > 100000 AND @reads_full < 1000,
              '4: sem o status, o banco percorre as 100.050 entradas do cliente para devolver 273');

SELECT '== 5. só status: não é prefixo ==' AS '';
EXPLAIN SELECT * FROM ci_orders WHERE status = 'pending';
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM ci_orders WHERE status = 'pending';
CALL ci_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'ALL'
              AND JSON_VALUE(@plan, '$.query_block.table.possible_keys') IS NULL,
              '5: não atende: full scan (ALL), o índice nem aparece em possible_keys');

SELECT '== 6. só created_at: não é prefixo ==' AS '';
EXPLAIN SELECT * FROM ci_orders WHERE created_at >= '2026-06-01' AND created_at < '2026-06-02';
EXPLAIN FORMAT=JSON INTO @plan SELECT * FROM ci_orders WHERE created_at >= '2026-06-01' AND created_at < '2026-06-02';
CALL ci_check(JSON_VALUE(@plan, '$.query_block.table.access_type') = 'ALL',
              '6: não atende: full scan (ALL)');
