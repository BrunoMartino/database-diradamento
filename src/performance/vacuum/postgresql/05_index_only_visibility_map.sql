-- VACUUM · PostgreSQL · 05: index-only scan e o visibility map (Experimento 2)
--
-- O visibility map marca as páginas em que todas as linhas são visíveis
-- para todo mundo. O Index Only Scan consulta esse mapa: página marcada,
-- ele nem visita o heap. UPDATE desmarca as páginas, e só o vacuum marca
-- de novo. "Index Only Scan" no plano com "Heap Fetches" alto é vacuum
-- atrasado, não índice ruim.
--
-- Cada momento é medido uma vez só: a própria leitura muda o resultado da
-- seguinte (o scan marca no índice as entradas de linhas mortas que achou).
--
-- Pressupõe 00_setup.sql. Medido depois do exemplo 04, com a tabela compacta.
-- Rodar: tools/run src/performance/vacuum/postgresql/05_index_only_visibility_map.sql

ALTER TABLE grades SET (autovacuum_enabled = off);  -- só no laboratório; em produção fica ligado
VACUUM grades;  -- parte de uma tabela com o vacuum em dia

-- A consulta medida: EXPLAIN (ANALYZE, BUFFERS) SELECT id FROM grades WHERE id BETWEEN ... AND ...
CREATE TEMP TABLE moments (moment_no serial, moment text, p jsonb);
CREATE PROCEDURE pg_temp.measure(label text, first_id int, last_id int) LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO moments (moment, p)
    SELECT label, perf_plan(format('SELECT id FROM grades WHERE id BETWEEN %s AND %s', first_id, last_id),
                            'ANALYZE, BUFFERS');
END $$;
CREATE TEMP VIEW moments_report AS
SELECT moment_no, moment,
       p -> 'Plan' ->> 'Node Type'           AS node,
       (p -> 'Plan' ->> 'Heap Fetches')::int AS heap_fetches,
       (p -> 'Plan' ->> 'Shared Hit Blocks')::int + (p -> 'Plan' ->> 'Shared Read Blocks')::int AS pages_touched,
       round((p ->> 'Execution Time')::numeric, 1) AS execution_ms
FROM moments;

CALL pg_temp.measure('tabela com vacuum em dia', 1, 100000);

UPDATE grades SET g = g + 1 WHERE id <= 1000000;
CALL pg_temp.measure('depois do UPDATE, sem vacuum', 1, 100000);

VACUUM grades;
CALL pg_temp.measure('depois do VACUUM', 1, 100000);

SELECT moment, node, heap_fetches, pages_touched, execution_ms FROM moments_report ORDER BY moment_no;

SELECT perf_check(bool_and(node = 'Index Only Scan'), 'o plano é Index Only Scan nos três momentos')
FROM moments_report;
SELECT perf_check((SELECT heap_fetches FROM moments_report WHERE moment_no = 1) = 0
              AND (SELECT heap_fetches FROM moments_report WHERE moment_no = 2) BETWEEN 199000 AND 200000
              AND (SELECT heap_fetches FROM moments_report WHERE moment_no = 3) = 0,
                  'Heap Fetches: 0 com vacuum em dia, cerca de 200000 depois do UPDATE, 0 depois do VACUUM');
SELECT perf_check((SELECT pages_touched FROM moments_report WHERE moment_no = 3)
                > (SELECT pages_touched FROM moments_report WHERE moment_no = 1),
                  'depois do VACUUM o scan toca mais páginas que no início: o índice ficou inchado');

-- Limpeza pequena: quando menos de 2% das páginas da tabela têm linhas
-- mortas, o VACUUM remove as linhas mas pula a limpeza dos índices (a saída
-- do VERBOSE diz "index scan bypassed"). As páginas não voltam para o mapa
-- e o Heap Fetches não zera. INDEX_CLEANUP ON obriga a limpeza completa.
UPDATE grades SET g = g + 1 WHERE id BETWEEN 5000001 AND 5100000;
VACUUM (VERBOSE) grades;
CALL pg_temp.measure('UPDATE em 100 mil linhas e VACUUM', 5000001, 5100000);

VACUUM (INDEX_CLEANUP ON) grades;
CALL pg_temp.measure('depois de VACUUM (INDEX_CLEANUP ON)', 5000001, 5100000);

SELECT moment, node, heap_fetches, pages_touched, execution_ms FROM moments_report WHERE moment_no > 3 ORDER BY moment_no;

SELECT perf_check((SELECT heap_fetches FROM moments_report WHERE moment_no = 4) > 0
              AND (SELECT heap_fetches FROM moments_report WHERE moment_no = 5) = 0,
                  'limpeza pequena: Heap Fetches fica acima de zero depois do VACUUM e só zera com INDEX_CLEANUP ON');
