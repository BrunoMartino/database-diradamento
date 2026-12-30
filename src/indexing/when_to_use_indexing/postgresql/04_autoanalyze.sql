-- Quando usar índice · PostgreSQL · 04: o auto-analyze conserta sozinho, mas não na hora
--
-- O mesmo tombo do exemplo 03, agora com o autovacuum ligado (o padrão). O
-- autovacuum dispara um ANALYZE automático quando as linhas alteradas passam
-- de autovacuum_analyze_threshold + autovacuum_analyze_scale_factor * linhas
-- (50 + 10% por padrão), mas só olha a tabela a cada autovacuum_naptime
-- (1 minuto por padrão). Entre a carga e esse momento, o plano é o errado.
--
-- O exemplo espera o auto-analyze acontecer: pode levar pouco mais de 1 minuto.
--
-- Rodar: tools/run src/indexing/when_to_use_indexing/postgresql/04_autoanalyze.sql

\ir _helpers.sql

DROP TABLE IF EXISTS wi_stale_auto;
CREATE TABLE wi_stale_auto (
    id      int  PRIMARY KEY,
    status  text NOT NULL,
    payload text NOT NULL
);
CREATE INDEX wi_stale_auto_status_idx ON wi_stale_auto (status);
INSERT INTO wi_stale_auto VALUES (1, 'pending', 'x'), (2, 'pending', 'x'), (3, 'pending', 'x');
ANALYZE wi_stale_auto;

SELECT '   configuração: autovacuum_analyze_threshold = ' || current_setting('autovacuum_analyze_threshold')
       || ', autovacuum_analyze_scale_factor = ' || current_setting('autovacuum_analyze_scale_factor')
       || ', autovacuum_naptime = ' || current_setting('autovacuum_naptime');

\echo '== 1. carga de 500.000 linhas e consulta logo em seguida, na mesma transação =='
-- O autovacuum só fica sabendo das linhas novas no COMMIT: dentro da
-- transação a estatística está garantidamente velha.
BEGIN;
INSERT INTO wi_stale_auto
SELECT g, CASE WHEN g % 100000 = 0 THEN 'pending' ELSE 'done' END, repeat('x', 60)
FROM generate_series(4, 500000) g;
EXPLAIN (ANALYZE, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM wi_stale_auto WHERE status = 'pending';
SELECT wi_check(wi_plan($$SELECT * FROM wi_stale_auto WHERE status = 'pending'$$) ~ '^Seq Scan on wi_stale_auto',
                'logo depois da carga: seq scan para devolver 8 linhas');
COMMIT;
SELECT clock_timestamp() AS committed_at \gset

\echo '== 2. esperando o auto-analyze (ninguém roda ANALYZE à mão) =='
DO $$
DECLARE
    started  timestamptz := clock_timestamp();
    analyzed timestamptz;
BEGIN
    LOOP
        PERFORM pg_stat_clear_snapshot();
        SELECT last_autoanalyze INTO analyzed FROM pg_stat_user_tables WHERE relname = 'wi_stale_auto';
        EXIT WHEN analyzed IS NOT NULL;
        IF clock_timestamp() - started > interval '180 seconds' THEN
            RAISE EXCEPTION 'não confere: o auto-analyze não rodou em 180 s';
        END IF;
        PERFORM pg_sleep(1);
    END LOOP;
END $$;
SELECT '   auto-analyze rodou ' || round(extract(epoch FROM last_autoanalyze - :'committed_at'::timestamptz))
       || ' s depois do COMMIT da carga (autovacuum_naptime = ' || current_setting('autovacuum_naptime') || ')'
FROM pg_stat_user_tables WHERE relname = 'wi_stale_auto';

\echo '== 3. a mesma consulta, sem ninguém ter mexido em nada =='
EXPLAIN (ANALYZE, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM wi_stale_auto WHERE status = 'pending';
SELECT wi_check(wi_plan($$SELECT * FROM wi_stale_auto WHERE status = 'pending'$$) ~ '^Index Scan using wi_stale_auto_status_idx',
                'depois do auto-analyze: a busca usa o índice');
