-- Índices compostos · PostgreSQL · 08: manter (customer_id) e (customer_id, status, created_at) ao mesmo tempo
--
-- O composto já atende tudo que o índice só em customer_id atende, porque
-- customer_id é o prefixo dele. Este arquivo mede o que se paga por manter
-- os dois: espaço, e trabalho de índice dobrado em todo insert.
--
-- Remover um índice existente que ficou redundante NÃO é o padrão: é uma das
-- decisões que se leva ao desenvolvedor (ver "Regra de conduta" no README).
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/indexing/composite_indexes/postgresql/08_redundant_prefix_index.sql

\ir _helpers.sql

-- Cópia de 500.000 pedidos, para os inserts do teste não mexerem em ci_orders.
CREATE OR REPLACE FUNCTION ci_dup_build() RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    DROP TABLE IF EXISTS ci_dup;
    CREATE TABLE ci_dup (LIKE ci_orders INCLUDING CONSTRAINTS);
    ALTER TABLE ci_dup ADD PRIMARY KEY (id);
    INSERT INTO ci_dup SELECT * FROM ci_orders WHERE id <= 500000;
END $$;

-- Insere mais 100.000 pedidos e devolve os registros de WAL gerados e o tempo.
CREATE OR REPLACE FUNCTION ci_dup_insert(OUT wal_records bigint, OUT ms numeric)
LANGUAGE plpgsql AS $$
DECLARE
    plan json;
BEGIN
    EXECUTE 'EXPLAIN (ANALYZE, WAL, TIMING OFF, FORMAT JSON)
             INSERT INTO ci_dup SELECT * FROM ci_orders WHERE id > 500000 AND id <= 600000' INTO plan;
    wal_records := (plan -> 0 -> 'Plan' ->> 'WAL Records')::bigint;
    ms := round((plan -> 0 ->> 'Execution Time')::numeric);
END $$;

\echo '== 1. insert de 100.000 pedidos: sem índice secundário, só com o composto, com os dois =='
SELECT ci_dup_build() \g /dev/null
SELECT wal_records AS wal_none, ms AS ms_none FROM ci_dup_insert() \gset

SELECT ci_dup_build() \g /dev/null
CREATE INDEX ci_dup_customer_status_created_idx ON ci_dup (customer_id, status, created_at);
SELECT wal_records AS wal_composite, ms AS ms_composite FROM ci_dup_insert() \gset

SELECT ci_dup_build() \g /dev/null
CREATE INDEX ci_dup_customer_status_created_idx ON ci_dup (customer_id, status, created_at);
CREATE INDEX ci_dup_customer_idx ON ci_dup (customer_id);
SELECT wal_records AS wal_both, ms AS ms_both FROM ci_dup_insert() \gset
ANALYZE ci_dup;

\echo '   registros de WAL: sem índice secundário' :wal_none '| só o composto' :wal_composite '| composto + (customer_id)' :wal_both
\echo '   tempo do insert:  sem índice secundário' :ms_none 'ms | só o composto' :ms_composite 'ms | composto + (customer_id)' :ms_both 'ms (uma execução; varia com a máquina)'
SELECT round((:wal_both - :wal_none)::numeric / (:wal_composite - :wal_none), 2) AS index_work_ratio \gset
\echo '   trabalho de índice (WAL além do que a tabela sozinha gera): os dois juntos custam' :index_work_ratio 'vezes o composto sozinho'
SELECT ci_check(:index_work_ratio BETWEEN 1.7 AND 2.3, 'manter os dois é pagar perto de duas vezes em todo insert');

\echo '== 2. espaço =='
\pset tuples_only off
SELECT indexrelid::regclass AS index, pg_size_pretty(pg_relation_size(indexrelid)) AS size
FROM pg_index WHERE indrelid = 'ci_dup'::regclass AND NOT indisprimary ORDER BY 1;
\pset tuples_only on

\echo '== 3. a consulta só por cliente, com os dois índices e só com o composto =='
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM ci_dup WHERE customer_id = 42;
SELECT ci_pages($$SELECT * FROM ci_dup WHERE customer_id = 42$$) AS pages_both \gset
SELECT ci_check(ci_plan($$SELECT * FROM ci_dup WHERE customer_id = 42$$) ~ 'ci_dup_customer_idx',
                'com os dois, o planner escolhe o índice simples (é o menor)');
DROP INDEX ci_dup_customer_idx;
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
SELECT * FROM ci_dup WHERE customer_id = 42;
SELECT ci_pages($$SELECT * FROM ci_dup WHERE customer_id = 42$$) AS pages_composite \gset
SELECT ci_check(ci_plan($$SELECT * FROM ci_dup WHERE customer_id = 42$$) ~ 'ci_dup_customer_status_created_idx',
                'sem o simples, a mesma consulta é atendida pelo prefixo do composto');
\echo '   páginas lidas: pelo índice simples' :pages_both '| pelo composto' :pages_composite
SELECT ci_check(:pages_composite <= :pages_both + 2, 'e lê praticamente as mesmas páginas');
