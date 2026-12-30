-- VACUUM · PostgreSQL 18 · 08: o teto do gatilho do autovacuum
--
-- O gatilho de limpeza é proporcional ao tamanho da tabela (50 + 20%): em
-- tabela muito grande, são dezenas de milhões de linhas mortas antes de o
-- autovacuum se mexer. O PostgreSQL 18 ganhou um teto para esse gatilho,
-- autovacuum_vacuum_max_threshold, com padrão de 100 milhões de linhas.
-- Aqui o teto é baixado numa tabela pequena para o efeito aparecer: com
-- 100 mil linhas o gatilho seria 20050; com teto de 1000, 2000 linhas
-- mortas bastam. O exemplo espera o autovacuum: cerca de 1 minuto.
--
-- Rodar: tools/run src/performance/vacuum/postgresql/08_pg18_vacuum_max_threshold.sql
-- servico: postgres18

\ir ../../explain/postgresql/_helpers.sql

SELECT perf_check(current_setting('server_version_num')::int >= 180000,
                  'rodando no PostgreSQL ' || current_setting('server_version'));

SELECT name, setting FROM pg_settings
WHERE name IN ('autovacuum_vacuum_threshold', 'autovacuum_vacuum_scale_factor', 'autovacuum_vacuum_max_threshold',
               'autovacuum_vacuum_insert_threshold', 'autovacuum_vacuum_insert_scale_factor')
ORDER BY name;

SELECT perf_check(current_setting('autovacuum_vacuum_max_threshold') = '100000000',
                  'autovacuum_vacuum_max_threshold existe no 18, com padrão 100000000');
SELECT perf_check(current_setting('autovacuum_vacuum_insert_threshold') = '1000'
                  AND current_setting('autovacuum_vacuum_insert_scale_factor') = '0.2',
                  'o gatilho por inserts continua 1000 + 20%');

-- Duas tabelas iguais, de 100 mil linhas; só uma com o teto baixado.
DROP TABLE IF EXISTS vacuum_capped_demo, vacuum_uncapped_demo;
CREATE TABLE vacuum_capped_demo   (id int PRIMARY KEY, n int) WITH (autovacuum_vacuum_max_threshold = 1000);
CREATE TABLE vacuum_uncapped_demo (id int PRIMARY KEY, n int);
INSERT INTO vacuum_capped_demo   SELECT i, 0 FROM generate_series(1, 100000) AS i;
INSERT INTO vacuum_uncapped_demo SELECT i, 0 FROM generate_series(1, 100000) AS i;
-- A sessão entrega os contadores de atividade ao servidor no máximo uma vez
-- por segundo. Isto força a entrega agora: os 100 mil inserts têm de ser
-- contados antes do VACUUM, que zera a conta de inserts, e não depois.
SELECT pg_stat_force_next_flush();
VACUUM (ANALYZE) vacuum_capped_demo;
VACUUM (ANALYZE) vacuum_uncapped_demo;

-- 2000 linhas mortas em cada uma: acima do teto de 1000, bem abaixo do gatilho comum de 20050.
UPDATE vacuum_capped_demo   SET n = n + 1 WHERE id <= 2000;
UPDATE vacuum_uncapped_demo SET n = n + 1 WHERE id <= 2000;
SELECT pg_stat_force_next_flush();  -- de novo: o autovacuum precisa enxergar as linhas mortas
SELECT relname, n_dead_tup FROM pg_stat_user_tables
WHERE relname IN ('vacuum_capped_demo', 'vacuum_uncapped_demo') ORDER BY relname;

\echo 'esperando o autovacuum passar na tabela com teto'
DO $$
DECLARE
    waited int := 0;
BEGIN
    LOOP
        PERFORM pg_stat_clear_snapshot();
        EXIT WHEN (SELECT last_autovacuum IS NOT NULL FROM pg_stat_user_tables WHERE relname = 'vacuum_capped_demo');
        IF waited >= 300 THEN
            RAISE EXCEPTION 'não confere: o autovacuum não passou em 5 minutos';
        END IF;
        PERFORM pg_sleep(1);
        waited := waited + 1;
    END LOOP;
END $$;

SELECT relname, n_dead_tup, last_autovacuum IS NOT NULL AS autovacuumed
FROM pg_stat_user_tables WHERE relname IN ('vacuum_capped_demo', 'vacuum_uncapped_demo') ORDER BY relname;

SELECT perf_check((SELECT last_autovacuum IS NOT NULL FROM pg_stat_user_tables WHERE relname = 'vacuum_capped_demo')
              AND (SELECT last_autovacuum IS NULL AND n_dead_tup = 2000 FROM pg_stat_user_tables WHERE relname = 'vacuum_uncapped_demo'),
                  'com teto de 1000 o autovacuum limpou; sem teto, as mesmas 2000 linhas mortas continuam lá');

DROP TABLE vacuum_capped_demo, vacuum_uncapped_demo;
