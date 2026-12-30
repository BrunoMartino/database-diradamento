-- Paginação · PostgreSQL · 00: a tabela posts, com 1 milhão de linhas
--
-- posts (id, author_id, title, body, created_at), com chave primária em id
-- e um índice em (created_at, id). Três posts dividem cada created_at, de
-- propósito: é o que o exemplo 04 precisa para mostrar o desempate. Os
-- valores saem do id, então a carga gera as mesmas linhas em qualquer
-- máquina e nos três bancos.
--
-- A carga leva alguns segundos. Se a tabela já está inteira, nada é
-- recarregado.
--
-- Rodar: tools/run src/performance/pagination/postgresql/00_setup.sql

-- Funções de conferência usadas pelos exemplos seguintes (perf_check e perf_plan).
\ir ../../explain/postgresql/_helpers.sql

-- A tabela já existe com o formato esperado?
SELECT to_regclass('posts') IS NOT NULL AS has_table \gset
\if :has_table
    SELECT (SELECT string_agg(attname || ' ' || format_type(atttypid, atttypmod), ', ' ORDER BY attnum)
            FROM pg_attribute
            WHERE attrelid = 'posts'::regclass AND attnum > 0 AND NOT attisdropped)
               = 'id bigint, author_id integer, title text, body text, created_at timestamp without time zone'
       AND (SELECT string_agg(indexrelid::regclass::text, ', ' ORDER BY indexrelid::regclass::text)
            FROM pg_index WHERE indrelid = 'posts'::regclass)
               = 'posts_created_at_id_idx, posts_pkey' AS same_shape \gset
\else
    \set same_shape false
\endif

-- E com as mesmas linhas? 500000500000 é a soma dos ids de 1 a 1 milhão.
\if :same_shape
    SELECT count(*) = 1000000 AND sum(id) = 500000500000 AND sum(author_id) = 498574650 AS intact FROM posts \gset
\else
    \set intact false
\endif

\if :intact
    \echo 'posts já está carregada: nada a recarregar'
\else
    \echo 'carregando posts: 1 milhão de linhas'
    DROP TABLE IF EXISTS posts;
    CREATE TABLE posts (
        id         bigint    NOT NULL,
        author_id  int       NOT NULL,
        title      text      NOT NULL,
        body       text      NOT NULL,
        created_at timestamp NOT NULL
    );
    INSERT INTO posts (id, author_id, title, body, created_at)
    SELECT i,
           1 + ('x' || left(md5(i::text), 4))::bit(16)::int % 1000,       -- 1000 autores
           'Post ' || i,
           repeat(md5(i::text), 4),                                       -- 128 caracteres
           timestamp '2026-01-01 00:00:00' + (i / 3) * interval '1 minute' -- 3 posts por minuto
    FROM generate_series(1, 1000000) AS i;
    ALTER TABLE posts ADD PRIMARY KEY (id);
    CREATE INDEX posts_created_at_id_idx ON posts (created_at, id);
\endif

VACUUM (ANALYZE) posts;

SELECT count(*) AS rows, min(id) AS first_id, max(id) AS last_id FROM posts;
SELECT pg_size_pretty(pg_relation_size('posts')) AS heap,
       pg_size_pretty(pg_indexes_size('posts'))  AS indexes;
SELECT id, author_id, title, left(body, 16) AS body_start, created_at FROM posts WHERE id <= 5 ORDER BY id;
