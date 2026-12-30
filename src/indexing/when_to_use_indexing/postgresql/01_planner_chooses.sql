-- Quando usar índice · PostgreSQL · 01: índice não é ordem, é oferta
--
-- A tabela wi_t tem um índice em f1 e outro em f2. A mesma consulta
-- (WHERE f1 = ? AND f2 = ?) recebe três planos diferentes, conforme
-- quantas linhas as estatísticas dizem que cada filtro devolve:
--   1. os dois índices combinados por bitmap;
--   2. um índice só, e o outro filtro conferido na linha;
--   3. nenhum índice: seq scan.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/indexing/when_to_use_indexing/postgresql/01_planner_chooses.sql

\ir _helpers.sql

\echo '== 1. f1 = 1 (5%) AND f2 = 4 (5%): sozinhos devolvem 50.000 linhas cada, juntos 2.500 =='
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM wi_t WHERE f1 = 1 AND f2 = 4;
SELECT wi_plan($$SELECT * FROM wi_t WHERE f1 = 1 AND f2 = 4$$) AS plan_and \gset
SELECT wi_check(:'plan_and' ~ 'BitmapAnd' AND :'plan_and' ~ 'wi_t_f1_idx' AND :'plan_and' ~ 'wi_t_f2_idx',
                'caso 1: os dois índices entram, combinados por BitmapAnd');

\echo '== 2. f1 = 99 (3 linhas) AND f2 = 4 (5%): um lado já é minúsculo =='
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM wi_t WHERE f1 = 99 AND f2 = 4;
SELECT wi_check(wi_plan($$SELECT * FROM wi_t WHERE f1 = 99 AND f2 = 4$$) ~ '^Index Scan using wi_t_f1_idx(.|\n)*Filter: \(f2 = 4\)',
                'caso 2: só o índice de f1; f2 = 4 vira filtro na linha');
SELECT wi_check(wi_plan($$SELECT * FROM wi_t WHERE f1 = 99 AND f2 = 4$$) !~ 'wi_t_f2_idx',
                'caso 2: o índice de f2 existe e foi ignorado');

\echo '== 3. f1 = 0: 75% da tabela =='
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM wi_t WHERE f1 = 0;
SELECT wi_check(wi_plan($$SELECT * FROM wi_t WHERE f1 = 0$$) ~ '^Seq Scan on wi_t',
                'caso 3: seq scan; o índice de f1, usado no caso 2, agora é ignorado');

\echo '== 3b. a conta do planner para f1 = 0: o mesmo filtro, com o índice à força =='
SELECT wi_cost($$SELECT * FROM wi_t WHERE f1 = 0$$)  AS seq_cost  \gset
SELECT wi_pages($$SELECT * FROM wi_t WHERE f1 = 0$$) AS seq_pages \gset
SELECT wi_ms($$SELECT * FROM wi_t WHERE f1 = 0$$)    AS seq_ms    \gset
-- Só para diagnóstico: desligar seq scan e bitmap obriga o planner a mostrar o plano com Index Scan.
SET enable_seqscan = off;
SET enable_bitmapscan = off;
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM wi_t WHERE f1 = 0;
SELECT wi_cost($$SELECT * FROM wi_t WHERE f1 = 0$$)  AS idx_cost  \gset
SELECT wi_pages($$SELECT * FROM wi_t WHERE f1 = 0$$) AS idx_pages \gset
SELECT wi_ms($$SELECT * FROM wi_t WHERE f1 = 0$$)    AS idx_ms    \gset
RESET enable_seqscan;
RESET enable_bitmapscan;
\echo '   seq scan:   custo estimado' :seq_cost '| páginas lidas' :seq_pages '| tempo' :seq_ms 'ms'
\echo '   index scan: custo estimado' :idx_cost '| páginas lidas' :idx_pages '| tempo' :idx_ms 'ms'
\echo '   (tempo: mediana de 3 execuções, com a tabela em cache; varia de máquina para máquina)'
SELECT wi_check(:idx_cost > :seq_cost, 'o plano com índice foi estimado mais caro que o seq scan: por isso perdeu');
SELECT wi_check(:idx_pages > :seq_pages, 'com 75% da tabela, o índice lê as mesmas páginas da tabela e mais as dele');

\echo '== 4. f1 = 99 OR f2 = 4: com OR o resultado cresce, e cada lado precisa ser buscado =='
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM wi_t WHERE f1 = 99 OR f2 = 4;
SELECT wi_plan($$SELECT * FROM wi_t WHERE f1 = 99 OR f2 = 4$$) AS plan_or \gset
SELECT wi_check(:'plan_or' ~ 'BitmapOr' AND :'plan_or' ~ 'wi_t_f1_idx' AND :'plan_or' ~ 'wi_t_f2_idx',
                'OR: os dois índices entram, unidos por BitmapOr');
