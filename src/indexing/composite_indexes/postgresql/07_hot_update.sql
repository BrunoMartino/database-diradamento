-- Índices compostos · PostgreSQL · 07: alterar coluna indexada impede o HOT update
--
-- HOT (heap-only tuple) é o atalho do PostgreSQL para UPDATE: se nenhuma
-- coluna indexada muda e a nova versão da linha cabe na mesma página, nenhum
-- índice é tocado. Quando o UPDATE altera uma coluna que faz parte de algum
-- índice (aqui, status, que está na chave do composto), o atalho não vale e
-- TODOS os índices da tabela recebem uma entrada nova, inclusive os de
-- colunas que não mudaram.
--
-- Medido com pg_stat_user_tables (n_tup_upd, n_tup_hot_upd), com a contagem
-- de entradas de cada índice (pgstattuple) e com os registros de WAL que o
-- próprio UPDATE gerou (EXPLAIN (ANALYZE, WAL), que vale só para o comando).
--
-- Rodar: tools/run src/indexing/composite_indexes/postgresql/07_hot_update.sql

\ir _helpers.sql
CREATE EXTENSION IF NOT EXISTS pgstattuple;

DROP TABLE IF EXISTS ci_hot;
-- fillfactor 70 deixa 30% de cada página livre para as novas versões das linhas;
-- autovacuum desligado nesta tabela para as contagens não mudarem no meio do exemplo.
CREATE TABLE ci_hot (
    id          int PRIMARY KEY,
    customer_id int NOT NULL,
    status      text NOT NULL,
    total       numeric(10, 2) NOT NULL,
    created_at  timestamp NOT NULL,
    note        text
) WITH (fillfactor = 70, autovacuum_enabled = off);
INSERT INTO ci_hot
SELECT g, g % 20000, 'pending', (g::bigint * 7907 % 99991) / 100.0,
       timestamp '2026-01-01' + make_interval(mins => (g::bigint * 7919 % 525600)::int), NULL
FROM generate_series(1, 200000) g;
CREATE INDEX ci_hot_customer_status_created_idx ON ci_hot (customer_id, status, created_at);
CREATE INDEX ci_hot_total_idx ON ci_hot (total);
VACUUM ANALYZE ci_hot;

-- Fotografia: updates acumulados da tabela e entradas de cada índice. A contagem do
-- pgstattuple inclui as entradas das páginas internas da árvore, por isso passa um
-- pouco do número de linhas; o que interessa aqui é a diferença entre duas fotos.
-- pg_stat_force_next_flush() manda as estatísticas do comando anterior para a visão
-- pg_stat_user_tables sem esperar o intervalo normal de envio.
CREATE OR REPLACE FUNCTION ci_hot_snapshot()
RETURNS TABLE (updates bigint, hot_updates bigint, pk_entries bigint, composite_entries bigint, total_entries bigint)
LANGUAGE plpgsql AS $$
BEGIN
    RETURN QUERY
    SELECT s.n_tup_upd, s.n_tup_hot_upd,
           (SELECT tuple_count FROM pgstattuple('ci_hot_pkey')),
           (SELECT tuple_count FROM pgstattuple('ci_hot_customer_status_created_idx')),
           (SELECT tuple_count FROM pgstattuple('ci_hot_total_idx'))
    FROM pg_stat_user_tables s WHERE s.relname = 'ci_hot';
END $$;

-- Executa um comando de escrita e devolve quantos registros de WAL ele gerou.
CREATE OR REPLACE FUNCTION ci_wal_records(stmt text) RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
    plan json;
BEGIN
    EXECUTE 'EXPLAIN (ANALYZE, WAL, TIMING OFF, FORMAT JSON) ' || stmt INTO plan;
    RETURN (plan -> 0 -> 'Plan' ->> 'WAL Records')::bigint;
END $$;

SELECT pg_stat_force_next_flush() \g /dev/null
SELECT * FROM ci_hot_snapshot() \gset before_

\echo '== 1. UPDATE em coluna não indexada (note), 10.000 linhas espalhadas pela tabela =='
SELECT ci_wal_records($$UPDATE ci_hot SET note = 'checked' WHERE id % 20 = 0$$) AS hot_wal \gset
SELECT pg_stat_force_next_flush() \g /dev/null
SELECT * FROM ci_hot_snapshot() \gset note_
SELECT :note_updates - :before_updates AS d_upd, :note_hot_updates - :before_hot_updates AS d_hot,
       :note_pk_entries - :before_pk_entries AS d_pk, :note_composite_entries - :before_composite_entries AS d_comp,
       :note_total_entries - :before_total_entries AS d_total \gset
\echo '   updates:' :d_upd '| deles HOT:' :d_hot '| registros de WAL:' :hot_wal
\echo '   entradas novas nos índices: pk' :d_pk '| composto' :d_comp '| total' :d_total
SELECT ci_check(:d_upd = 10000 AND :d_hot = 10000, 'os 10.000 updates foram HOT');
SELECT ci_check(:note_pk_entries = :before_pk_entries AND :note_composite_entries = :before_composite_entries
                AND :note_total_entries = :before_total_entries,
                'nenhum dos três índices recebeu entrada nova');

\echo '== 2. UPDATE em coluna da chave do composto (status), outras 10.000 linhas =='
SELECT ci_wal_records($$UPDATE ci_hot SET status = 'paid' WHERE id % 20 = 1$$) AS cold_wal \gset
SELECT pg_stat_force_next_flush() \g /dev/null
SELECT * FROM ci_hot_snapshot() \gset status_
SELECT :status_updates - :note_updates AS d_upd, :status_hot_updates - :note_hot_updates AS d_hot,
       :status_pk_entries - :note_pk_entries AS d_pk, :status_composite_entries - :note_composite_entries AS d_comp,
       :status_total_entries - :note_total_entries AS d_total \gset
\echo '   updates:' :d_upd '| deles HOT:' :d_hot '| registros de WAL:' :cold_wal
\echo '   entradas novas nos índices: pk' :d_pk '| composto' :d_comp '| total' :d_total
SELECT ci_check(:d_upd = 10000 AND :d_hot = 0, 'nenhum dos 10.000 updates foi HOT');
SELECT ci_check(:d_comp BETWEEN 10000 AND 10500,
                'o índice composto recebeu 10.000 entradas novas (as antigas só saem no VACUUM)');
SELECT ci_check(:d_pk BETWEEN 10000 AND 10500 AND :d_total BETWEEN 10000 AND 10500,
                'e os outros dois também: pk e total ganharam 10.000 entradas cada, sem id nem total terem mudado');
SELECT ci_check(:cold_wal > 3 * :hot_wal, 'o update não HOT gerou mais que o triplo de registros de WAL');

\echo '== 3. o HOT também depende de espaço na página: a mesma tabela com fillfactor 100 =='
DROP TABLE IF EXISTS ci_hot_full;
CREATE TABLE ci_hot_full (LIKE ci_hot INCLUDING INDEXES) WITH (fillfactor = 100, autovacuum_enabled = off);
INSERT INTO ci_hot_full SELECT * FROM ci_hot WHERE id > 100000;
VACUUM ANALYZE ci_hot_full;
-- 10.000 linhas espalhadas (uma a cada 10), para cada página cheia receber poucas versões novas.
UPDATE ci_hot_full SET note = 'checked' WHERE id % 10 = 0;
SELECT pg_stat_force_next_flush() \g /dev/null
SELECT n_tup_upd AS full_updates, n_tup_hot_upd AS full_hot FROM pg_stat_user_tables WHERE relname = 'ci_hot_full' \gset
\echo '   updates:' :full_updates '| HOT:' :full_hot
SELECT ci_check(:full_updates = 10000 AND :full_hot < :full_updates / 2,
                'página cheia: mesmo sem tocar em coluna indexada, a maioria dos updates não consegue ser HOT');
