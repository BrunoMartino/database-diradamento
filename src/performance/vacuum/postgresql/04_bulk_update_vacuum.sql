-- VACUUM · PostgreSQL · 04: UPDATE em massa, e o que o VACUUM devolve (Experimento 1)
--
-- UPDATE não altera a linha no lugar: grava uma versão nova e deixa a
-- antiga morta. Atualizar 30% das linhas deixa o heap 30% maior. VACUUM
-- remove as mortas e o espaço vira livre DENTRO da tabela (o arquivo não
-- encolhe): o UPDATE seguinte cabe nele. Os índices incham e não
-- desincham: REINDEX CONCURRENTLY os reconstrói sem tocar no heap. VACUUM
-- FULL devolve tudo, reescrevendo tabela e índices num arquivo novo.
--
-- Leva em torno de 3 minutos.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/vacuum/postgresql/04_bulk_update_vacuum.sql

ALTER TABLE grades SET (autovacuum_enabled = off);  -- só no laboratório; em produção fica ligado

-- Preparação: a tabela pode chegar aqui com o espaço livre deixado pelos
-- exemplos anteriores. VACUUM FULL a devolve ao tamanho de recém-carregada,
-- e os contadores de pg_stat_user_tables recomeçam do zero.
VACUUM FULL grades;
SELECT pg_stat_reset_single_table_counters('grades'::regclass);
VACUUM (ANALYZE) grades;

-- Uma linha por passo: tamanho do heap, dos índices e linhas mortas.
CREATE TEMP TABLE steps (step_no serial, step text, heap text, indexes text, dead_rows bigint);
CREATE PROCEDURE pg_temp.record_step(label text) LANGUAGE plpgsql AS $$
BEGIN
    PERFORM pg_stat_force_next_flush();
    COMMIT;  -- o commit entrega as estatísticas da sessão; a leitura abaixo já as enxerga
    PERFORM pg_stat_clear_snapshot();
    INSERT INTO steps (step, heap, indexes, dead_rows)
    SELECT label, pg_size_pretty(pg_relation_size('grades')), pg_size_pretty(pg_indexes_size('grades')), n_dead_tup
    FROM pg_stat_user_tables WHERE relname = 'grades';
END $$;

CALL pg_temp.record_step('início');
SELECT pg_relation_filepath('grades') AS file_at_start \gset

UPDATE grades SET g = g + 1 WHERE id <= 3000000;
CALL pg_temp.record_step('UPDATE em 3M de linhas');

-- O que pg_stat_user_tables mostra logo depois do UPDATE.
SELECT n_live_tup, n_dead_tup, last_autovacuum, last_autoanalyze
FROM pg_stat_user_tables WHERE relname = 'grades';

VACUUM grades;
CALL pg_temp.record_step('VACUUM');

UPDATE grades SET g = g + 1 WHERE id > 3000000 AND id <= 6000000;
CALL pg_temp.record_step('UPDATE em outras 3M de linhas');

VACUUM (VERBOSE) grades;
CALL pg_temp.record_step('VACUUM');
SELECT pg_relation_filepath('grades') AS file_after_vacuum \gset

-- Só os índices, sem travar a tabela para escrita.
\timing on
REINDEX TABLE CONCURRENTLY grades;
\timing off
CALL pg_temp.record_step('REINDEX TABLE CONCURRENTLY');

\timing on
VACUUM FULL grades;
\timing off
CALL pg_temp.record_step('VACUUM FULL');
SELECT pg_relation_filepath('grades') AS file_after_vacuum_full \gset

SELECT step, heap, indexes, dead_rows FROM steps ORDER BY step_no;

SELECT perf_check((SELECT dead_rows FROM steps WHERE step_no = 2) = 3000000
              AND (SELECT heap FROM steps WHERE step_no = 2) <> (SELECT heap FROM steps WHERE step_no = 1),
                  'o UPDATE de 3 milhões de linhas deixou 3000000 linhas mortas e o heap maior');
SELECT perf_check((SELECT heap FROM steps WHERE step_no = 3) = (SELECT heap FROM steps WHERE step_no = 2)
              AND (SELECT dead_rows FROM steps WHERE step_no = 3) = 0,
                  'VACUUM zerou as linhas mortas e não diminuiu o arquivo');
SELECT perf_check((SELECT heap FROM steps WHERE step_no = 4) = (SELECT heap FROM steps WHERE step_no = 3),
                  'o segundo UPDATE de 3 milhões coube no espaço liberado: o heap não cresceu');
SELECT perf_check((SELECT indexes FROM steps WHERE step_no = 5) = (SELECT indexes FROM steps WHERE step_no = 4)
              AND (SELECT indexes FROM steps WHERE step_no = 4) <> (SELECT indexes FROM steps WHERE step_no = 2),
                  'os índices cresceram de novo no segundo UPDATE e o VACUUM não os diminuiu');
SELECT perf_check((SELECT heap FROM steps WHERE step_no = 6) = (SELECT heap FROM steps WHERE step_no = 5)
              AND (SELECT indexes FROM steps WHERE step_no = 6) = (SELECT indexes FROM steps WHERE step_no = 1),
                  'REINDEX CONCURRENTLY devolveu os índices ao tamanho do início e não mexeu no heap');
SELECT perf_check((SELECT heap FROM steps WHERE step_no = 7) = (SELECT heap FROM steps WHERE step_no = 1)
              AND (SELECT indexes FROM steps WHERE step_no = 7) = (SELECT indexes FROM steps WHERE step_no = 1),
                  'VACUUM FULL devolveu heap e índices ao tamanho do início');

-- VACUUM trabalha no mesmo arquivo; VACUUM FULL grava a tabela inteira num
-- arquivo novo (por isso precisa de disco para a cópia).
SELECT :'file_at_start' AS file_at_start, :'file_after_vacuum' AS file_after_vacuum,
       :'file_after_vacuum_full' AS file_after_vacuum_full;
SELECT perf_check(:'file_at_start' = :'file_after_vacuum' AND :'file_after_vacuum' <> :'file_after_vacuum_full',
                  'VACUUM manteve o arquivo da tabela; VACUUM FULL trocou por um arquivo novo');

-- VACUUM FULL reescreve a tabela e deixa o visibility map vazio: nenhuma
-- página marcada como toda visível. Um VACUUM comum em seguida o refaz.
SELECT relpages, relallvisible FROM pg_class WHERE relname = 'grades';
SELECT perf_check(relallvisible = 0, 'depois do VACUUM FULL: 0 páginas marcadas no visibility map')
FROM pg_class WHERE relname = 'grades';
VACUUM grades;
SELECT relpages, relallvisible FROM pg_class WHERE relname = 'grades';
SELECT perf_check(relallvisible = relpages, 'depois de um VACUUM comum: todas as páginas marcadas')
FROM pg_class WHERE relname = 'grades';
