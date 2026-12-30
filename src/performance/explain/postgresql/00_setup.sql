-- EXPLAIN · PostgreSQL · 00: a tabela grades, com 10 milhões de linhas
--
-- grades (id, g = nota de 0 a 100, name = nome do aluno), com índice em id
-- e em g e SEM índice em name. É a tabela dos exemplos de explain,
-- explain_analyze e vacuum. Nota e nome saem do md5 do id (os 8 últimos
-- dígitos hexadecimais viram um número de 0 a 1, vezes 100, arredondado;
-- os 18 primeiros são o nome): a carga gera as mesmas 10 milhões de linhas
-- em qualquer máquina, e as cargas de mysql/ e mongodb/ geram as mesmas
-- linhas nos outros dois bancos.
--
-- A carga leva em torno de um minuto. Se a tabela já está inteira (mesmas
-- colunas, mesmos índices, mesmas linhas, sem inchaço), nada é recarregado.
--
-- Rodar: tools/run src/performance/explain/postgresql/00_setup.sql

-- Funções de conferência usadas pelos exemplos seguintes (perf_check e perf_plan).
\ir _helpers.sql

-- A tabela já existe com o formato esperado? (colunas, índices, sem opções
-- de armazenamento e sem ter crescido além de 2% do tamanho recém-carregado)
SELECT to_regclass('grades') IS NOT NULL AS has_table \gset
\if :has_table
    SELECT (SELECT string_agg(attname || ' ' || format_type(atttypid, atttypmod), ', ' ORDER BY attnum)
            FROM pg_attribute
            WHERE attrelid = 'grades'::regclass AND attnum > 0 AND NOT attisdropped)
               = 'id integer, g double precision, name text'
       AND (SELECT string_agg(indexrelid::regclass::text, ', ' ORDER BY indexrelid::regclass::text)
            FROM pg_index WHERE indrelid = 'grades'::regclass)
               = 'grades_g_idx, grades_pkey'
       AND (SELECT reloptions IS NULL FROM pg_class WHERE oid = 'grades'::regclass)
       AND pg_relation_size('grades') <= 83334 * 8192 * 1.02
       AND pg_indexes_size('grades')  <= 449593344 * 1.02 AS same_shape \gset
\else
    \set same_shape false
\endif

-- E com as mesmas linhas? 499859859 é a soma das notas que a carga gera.
\if :same_shape
    SELECT count(*) = 10000000 AND sum(g) = 499859859 AS intact FROM grades \gset
\else
    \set intact false
\endif

\if :intact
    \echo 'grades já está carregada: nada a recarregar'
\else
    \echo 'carregando grades: 10 milhões de linhas'
    DROP TABLE IF EXISTS grades;
    CREATE TABLE grades (
        id   int              NOT NULL,
        g    double precision NOT NULL,
        name text             NOT NULL
    );
    INSERT INTO grades (id, g, name)
    SELECT i,
           round(('x' || substr(md5(i::text), 25, 8))::bit(32)::bigint / 2^32 * 100),  -- nota de 0 a 100
           left(md5(i::text), 18)                                                      -- 18 caracteres hexadecimais
    FROM generate_series(1, 10000000) AS i;
    ALTER TABLE grades ADD PRIMARY KEY (id);
    CREATE INDEX grades_g_idx ON grades (g);
\endif

-- Todo tema começa com a faxina e as estatísticas em dia. VACUUM marca as
-- páginas como visíveis (index-only scan depende disso) e só visita as que
-- mudaram; ANALYZE colhe, de uma amostra, as estatísticas que o planner usa.
VACUUM (ANALYZE) grades;

SELECT count(*) AS rows, min(id) AS first_id, max(id) AS last_id FROM grades;
SELECT pg_size_pretty(pg_relation_size('grades')) AS heap,
       pg_size_pretty(pg_indexes_size('grades'))  AS indexes;
SELECT * FROM grades WHERE id IN (1, 2, 5000000) ORDER BY id;
