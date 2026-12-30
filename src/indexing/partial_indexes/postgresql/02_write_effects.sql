-- Índices parciais · PostgreSQL · 02: efeito nas escritas
--
-- Três tabelas iguais, que só diferem no índice em status: nenhum, parcial
-- (WHERE status = 'active') e cheio. As mesmas escritas rodam nas três e
-- cada uma é medida em WAL gerado (o que o comando teve de gravar) e em
-- entradas no índice. Prova os três efeitos do tema:
--   1. insert fora da condição não toca o índice parcial;
--   2. todo pedido nasce ativo: esse insert paga o mesmo no parcial e no cheio;
--   3. update que tira a linha da condição não escreve no índice parcial, e
--      a entrada antiga só sai de lá no VACUUM.
--
-- Rodar: tools/run src/indexing/partial_indexes/postgresql/02_write_effects.sql

\ir _helpers.sql

DROP TABLE IF EXISTS pi_w_none, pi_w_partial, pi_w_full;
-- autovacuum desligado nas três: a limpeza do passo 4 tem de ser a nossa.
CREATE TABLE pi_w_none (
    id          int           PRIMARY KEY,
    customer_id int           NOT NULL,
    status      text          NOT NULL,
    total       numeric(10,2) NOT NULL,
    created_at  timestamptz   NOT NULL
) WITH (autovacuum_enabled = off);
CREATE TABLE pi_w_partial (LIKE pi_w_none, PRIMARY KEY (id)) WITH (autovacuum_enabled = off);
CREATE TABLE pi_w_full    (LIKE pi_w_none, PRIMARY KEY (id)) WITH (autovacuum_enabled = off);

CREATE INDEX pi_w_partial_active ON pi_w_partial (status) WHERE status = 'active';
CREATE INDEX pi_w_full_status    ON pi_w_full    (status);

CREATE TEMP TABLE pi_w_log (step int, index_on_status text, wal_records bigint, wal_bytes bigint);

-- As linhas de cada passo, iguais para as três tabelas.
\set outside 'SELECT g, g % 20000 + 1, ''completed'', 10, now() FROM generate_series(1, 100000) AS g'
\set inside  'SELECT g, g % 20000 + 1, ''active'', 10, now() FROM generate_series(100001, 200000) AS g'
\set leave   'SET status = ''completed'' WHERE id BETWEEN 100001 AND 150000'

\echo
\echo '== 1. Insert FORA da condição: 100.000 pedidos que já entram concluídos =='
INSERT INTO pi_w_log SELECT 1, 'nenhum',  * FROM pi_wal('INSERT INTO pi_w_none '    || :'outside');
INSERT INTO pi_w_log SELECT 1, 'parcial', * FROM pi_wal('INSERT INTO pi_w_partial ' || :'outside');
INSERT INTO pi_w_log SELECT 1, 'cheio',   * FROM pi_wal('INSERT INTO pi_w_full '    || :'outside');
\pset tuples_only off
SELECT index_on_status, wal_records, pg_size_pretty(wal_bytes) AS wal FROM pi_w_log WHERE step = 1;
SELECT pi_index_entries('pi_w_partial_active') AS partial_entries,
       pi_index_entries('pi_w_full_status')    AS full_entries;
\pset tuples_only on
SELECT pi_check(pi_index_entries('pi_w_partial_active') = 0,
                'o índice parcial continua vazio: linha fora da condição não entra');
SELECT pi_check((SELECT abs(p.wal_records - n.wal_records) * 200 < n.wal_records
                 FROM pi_w_log p, pi_w_log n
                 WHERE p.step = 1 AND n.step = 1 AND p.index_on_status = 'parcial' AND n.index_on_status = 'nenhum'),
                'o insert gera o mesmo WAL com o parcial e sem índice nenhum');
SELECT pi_check((SELECT f.wal_records >= n.wal_records + 100000
                 FROM pi_w_log f, pi_w_log n
                 WHERE f.step = 1 AND n.step = 1 AND f.index_on_status = 'cheio' AND n.index_on_status = 'nenhum'),
                'com o cheio, cada uma das 100.000 linhas grava uma entrada a mais');

\echo
\echo '== 2. Insert DENTRO da condição: 100.000 pedidos que nascem ativos =='
INSERT INTO pi_w_log SELECT 2, 'nenhum',  * FROM pi_wal('INSERT INTO pi_w_none '    || :'inside');
INSERT INTO pi_w_log SELECT 2, 'parcial', * FROM pi_wal('INSERT INTO pi_w_partial ' || :'inside');
INSERT INTO pi_w_log SELECT 2, 'cheio',   * FROM pi_wal('INSERT INTO pi_w_full '    || :'inside');
\pset tuples_only off
SELECT index_on_status, wal_records, pg_size_pretty(wal_bytes) AS wal FROM pi_w_log WHERE step = 2;
SELECT pi_index_entries('pi_w_partial_active') AS partial_entries,
       pi_index_entries('pi_w_full_status')    AS full_entries;
\pset tuples_only on
SELECT pi_check(pi_index_entries('pi_w_partial_active') = 100000,
                'as 100.000 linhas ativas entraram no índice parcial');
SELECT pi_check((SELECT abs(p.wal_records - f.wal_records) * 100 < f.wal_records
                    AND p.wal_records >= n.wal_records + 100000
                 FROM pi_w_log p, pi_w_log f, pi_w_log n
                 WHERE p.step = 2 AND f.step = 2 AND n.step = 2 AND p.index_on_status = 'parcial'
                   AND f.index_on_status = 'cheio' AND n.index_on_status = 'nenhum'),
                'quem nasce ativo paga o mesmo no parcial e no cheio: aqui o parcial não acelera o insert');

\echo
\echo '== 3. Update que tira a linha da condição: 50.000 ativos viram concluídos =='
INSERT INTO pi_w_log SELECT 3, 'nenhum',  * FROM pi_wal('UPDATE pi_w_none '    || :'leave');
INSERT INTO pi_w_log SELECT 3, 'parcial', * FROM pi_wal('UPDATE pi_w_partial ' || :'leave');
INSERT INTO pi_w_log SELECT 3, 'cheio',   * FROM pi_wal('UPDATE pi_w_full '    || :'leave');
\pset tuples_only off
SELECT index_on_status, wal_records, pg_size_pretty(wal_bytes) AS wal FROM pi_w_log WHERE step = 3;
SELECT (SELECT count(*) FROM pi_w_partial WHERE status = 'active') AS active_rows,
       pi_index_entries('pi_w_partial_active')                     AS partial_entries,
       pi_index_entries('pi_w_full_status')                        AS full_entries;
\pset tuples_only on
SELECT pi_check((SELECT abs(p.wal_records - n.wal_records) * 200 < n.wal_records
                 FROM pi_w_log p, pi_w_log n
                 WHERE p.step = 3 AND n.step = 3 AND p.index_on_status = 'parcial' AND n.index_on_status = 'nenhum'),
                'o update não escreve nada no índice parcial: a versão nova da linha fica de fora');
SELECT pi_check(pi_index_entries('pi_w_full_status') = 250000,
                'no cheio, cada linha alterada ganha uma entrada nova (200.000 + 50.000)');
SELECT pi_check((SELECT count(*) FROM pi_w_partial WHERE status = 'active') = 50000
                AND pi_index_entries('pi_w_partial_active') = 100000,
                'restam 50.000 ativos, mas o parcial ainda guarda as 100.000 entradas: as antigas não saíram');

\echo
\echo '== 4. Quem remove as entradas antigas é o VACUUM =='
VACUUM pi_w_partial;
VACUUM pi_w_full;
\pset tuples_only off
SELECT pi_index_entries('pi_w_partial_active') AS partial_entries,
       pi_index_entries('pi_w_full_status')    AS full_entries;
\pset tuples_only on
SELECT pi_check(pi_index_entries('pi_w_partial_active') = 50000,
                'depois do VACUUM o parcial tem as 50.000 entradas dos pedidos que continuam ativos');
SELECT pi_check(pi_index_entries('pi_w_full_status') = 200000,
                'e o cheio volta a ter uma entrada por linha (200.000)');

DROP TABLE pi_w_none, pi_w_partial, pi_w_full;
