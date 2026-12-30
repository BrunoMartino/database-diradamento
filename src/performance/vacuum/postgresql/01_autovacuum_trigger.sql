-- VACUUM · PostgreSQL · 01: o gatilho do autovacuum
--
-- O autovacuum acorda a cada autovacuum_naptime (1 minuto) e decide tabela
-- por tabela. São três gatilhos, todos "base + fator × linhas da tabela":
--   limpeza   n_dead_tup            > 50   + 20%
--   analyze   linhas alteradas      > 50   + 10%
--   inserts   linhas inseridas      > 1000 + 20%   (desde o PostgreSQL 13)
-- Aqui, na tabela de 10 milhões: 1 milhão de linhas mortas não dispara
-- nada; com 2,5 milhões o autovacuum limpa e analisa. Em tabelas pequenas,
-- no mesmo intervalo: a que só recebe insert é limpa sem ter nenhuma linha
-- morta, e a que teve o fator baixado (autovacuum_vacuum_scale_factor) é
-- limpa com uma quantidade de linhas mortas que a tabela padrão ignora.
--
-- O exemplo espera o autovacuum de verdade: leva em torno de 4 minutos.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/vacuum/postgresql/01_autovacuum_trigger.sql

SELECT name, setting, unit FROM pg_settings
WHERE name IN ('autovacuum', 'autovacuum_naptime',
               'autovacuum_vacuum_threshold', 'autovacuum_vacuum_scale_factor',
               'autovacuum_analyze_threshold', 'autovacuum_analyze_scale_factor',
               'autovacuum_vacuum_insert_threshold', 'autovacuum_vacuum_insert_scale_factor')
ORDER BY name;

-- O teto do gatilho de limpeza (autovacuum_vacuum_max_threshold) só existe
-- a partir do PostgreSQL 18: ver o exemplo 08.
SELECT perf_check(NOT EXISTS (SELECT FROM pg_settings WHERE name = 'autovacuum_vacuum_max_threshold'),
                  'PostgreSQL 16: autovacuum_vacuum_max_threshold não existe');

-- Preparação: a tabela pode chegar aqui com páginas a mais, deixadas por
-- outros exemplos. VACUUM FULL a devolve ao tamanho de recém-carregada,
-- para os gatilhos abaixo serem os de uma tabela cheia de 10 milhões de linhas.
VACUUM FULL grades;
VACUUM (ANALYZE) grades;

-- Os gatilhos da grades, calculados com as linhas que o planner acredita que ela tem.
ALTER TABLE grades RESET (autovacuum_enabled);  -- autovacuum ligado, como em produção
SELECT reltuples::bigint AS estimated_rows,
       (current_setting('autovacuum_vacuum_threshold')::int
        + current_setting('autovacuum_vacuum_scale_factor')::float8 * reltuples)::bigint  AS vacuum_trigger,
       (current_setting('autovacuum_analyze_threshold')::int
        + current_setting('autovacuum_analyze_scale_factor')::float8 * reltuples)::bigint AS analyze_trigger,
       (current_setting('autovacuum_vacuum_insert_threshold')::int
        + current_setting('autovacuum_vacuum_insert_scale_factor')::float8 * reltuples)::bigint AS insert_trigger
FROM pg_class WHERE relname = 'grades';

-- Uma tabela pequena que só recebe insert, para o terceiro gatilho:
-- 100 mil linhas (gatilho de inserts = 1000 + 20% = 21000) e mais 30 mil.
DROP TABLE IF EXISTS vacuum_inserts_demo;
CREATE TABLE vacuum_inserts_demo (id int PRIMARY KEY, note text);
INSERT INTO vacuum_inserts_demo SELECT i, 'x' FROM generate_series(1, 100000) AS i;
-- A sessão entrega os contadores de atividade ao servidor no máximo uma vez
-- por segundo. Isto força a entrega agora: os 100 mil inserts têm de ser
-- contados antes do VACUUM, que zera a conta de inserts, e não depois.
SELECT pg_stat_force_next_flush();
VACUUM (ANALYZE) vacuum_inserts_demo;
INSERT INTO vacuum_inserts_demo SELECT i, 'x' FROM generate_series(100001, 130000) AS i;
SELECT pg_stat_force_next_flush();
SELECT relname, n_dead_tup, n_ins_since_vacuum FROM pg_stat_user_tables WHERE relname = 'vacuum_inserts_demo';
SELECT perf_check(n_ins_since_vacuum = 30000 AND n_dead_tup = 0,
                  'tabela só com inserts: 30000 inserts desde o último vacuum, 0 linhas mortas')
FROM pg_stat_user_tables WHERE relname = 'vacuum_inserts_demo';

-- Duas tabelas iguais de 100 mil linhas, cada uma com 5000 linhas mortas.
-- O gatilho padrão é 50 + 20% = 20050: 5000 não dispara. Numa delas o fator
-- foi baixado para 1% (gatilho = 50 + 1000 = 1050), que é como se ajusta o
-- autovacuum de uma tabela grande sem mexer na configuração do servidor.
DROP TABLE IF EXISTS vacuum_factor_demo, vacuum_default_demo;
CREATE TABLE vacuum_factor_demo  (id int PRIMARY KEY, n int NOT NULL);
CREATE TABLE vacuum_default_demo (id int PRIMARY KEY, n int NOT NULL);
ALTER TABLE vacuum_factor_demo SET (autovacuum_vacuum_scale_factor = 0.01);
INSERT INTO vacuum_factor_demo  SELECT i, 0 FROM generate_series(1, 100000) AS i;
INSERT INTO vacuum_default_demo SELECT i, 0 FROM generate_series(1, 100000) AS i;
SELECT pg_stat_force_next_flush();
VACUUM (ANALYZE) vacuum_factor_demo;
VACUUM (ANALYZE) vacuum_default_demo;
UPDATE vacuum_factor_demo  SET n = n + 1 WHERE id <= 5000;
UPDATE vacuum_default_demo SET n = n + 1 WHERE id <= 5000;

-- De onde a grades parte.
CREATE TEMP TABLE baseline AS
SELECT autovacuum_count, autoanalyze_count FROM pg_stat_user_tables WHERE relname = 'grades';

-- Passo 1: 1 milhão de linhas mortas, metade do gatilho de limpeza.
UPDATE grades SET g = g + 1 WHERE id <= 1000000;
SELECT pg_stat_force_next_flush();
SELECT n_dead_tup, n_mod_since_analyze FROM pg_stat_user_tables WHERE relname = 'grades';

\echo 'esperando 80 segundos: mais de um ciclo do autovacuum'
SELECT pg_sleep(80);

SELECT n_dead_tup, last_autovacuum, last_autoanalyze FROM pg_stat_user_tables WHERE relname = 'grades';
SELECT perf_check(s.autovacuum_count = b.autovacuum_count AND s.autoanalyze_count = b.autoanalyze_count
                  AND s.n_dead_tup >= 1000000,
                  '80 s depois de 1 milhão de updates: o autovacuum não limpou nem analisou a grades')
FROM pg_stat_user_tables AS s, baseline AS b WHERE s.relname = 'grades';

-- Enquanto isso, a tabela que só recebeu insert foi limpa, sem linha morta nenhuma.
SELECT relname, n_dead_tup, n_ins_since_vacuum, last_autovacuum IS NOT NULL AS autovacuumed
FROM pg_stat_user_tables WHERE relname = 'vacuum_inserts_demo';
SELECT perf_check(last_autovacuum IS NOT NULL AND n_dead_tup = 0,
                  'tabela só com inserts: autovacuum disparado por 30000 inserts (gatilho 21000), com 0 linhas mortas')
FROM pg_stat_user_tables WHERE relname = 'vacuum_inserts_demo';

-- E a tabela com o fator baixado para 1% foi limpa; a gêmea, com as mesmas 5000 linhas mortas, não.
SELECT relname, n_dead_tup, last_autovacuum IS NOT NULL AS autovacuumed
FROM pg_stat_user_tables WHERE relname IN ('vacuum_factor_demo', 'vacuum_default_demo') ORDER BY relname;
SELECT perf_check((SELECT last_autovacuum IS NOT NULL FROM pg_stat_user_tables WHERE relname = 'vacuum_factor_demo')
              AND (SELECT last_autovacuum IS NULL AND n_dead_tup = 5000 FROM pg_stat_user_tables WHERE relname = 'vacuum_default_demo'),
                  'fator de 1% na tabela: limpa com 5000 linhas mortas; com o padrão de 20%, as mesmas 5000 continuam lá');

-- Passo 2: mais 1,5 milhão. Agora são 2,5 milhões de linhas mortas, acima do gatilho.
UPDATE grades SET g = g + 1 WHERE id > 1000000 AND id <= 2500000;
CREATE TEMP TABLE second_update AS SELECT clock_timestamp() AS finished_at;
SELECT pg_stat_force_next_flush();
SELECT n_dead_tup, n_mod_since_analyze FROM pg_stat_user_tables WHERE relname = 'grades';

\echo 'esperando o autovacuum passar na grades'
DO $$
DECLARE
    waited int := 0;
BEGIN
    LOOP
        PERFORM pg_stat_clear_snapshot();
        EXIT WHEN (SELECT s.autovacuum_count > b.autovacuum_count AND s.autoanalyze_count > b.autoanalyze_count
                   FROM pg_stat_user_tables AS s, baseline AS b WHERE s.relname = 'grades');
        IF waited >= 600 THEN
            RAISE EXCEPTION 'não confere: o autovacuum não passou na grades em 10 minutos';
        END IF;
        PERFORM pg_sleep(1);
        waited := waited + 1;
    END LOOP;
END $$;

SELECT n_dead_tup,
       round(extract(epoch FROM last_autovacuum - finished_at))  AS vacuum_done_seconds_after_update,
       round(extract(epoch FROM last_autoanalyze - finished_at)) AS analyze_done_seconds_after_update
FROM pg_stat_user_tables, second_update WHERE relname = 'grades';
SELECT perf_check(n_dead_tup < 100000,
                  'com 2,5 milhões de linhas mortas o autovacuum limpou e analisou a grades sozinho')
FROM pg_stat_user_tables WHERE relname = 'grades';

-- Daqui em diante os exemplos desligam o autovacuum na tabela, para o
-- resultado não depender da hora em que ele passa. Em produção fica ligado.
ALTER TABLE grades SET (autovacuum_enabled = off);
DROP TABLE vacuum_inserts_demo, vacuum_factor_demo, vacuum_default_demo;
