-- Indexação no PostgreSQL · PostgreSQL · 06: o MVCC guarda a versão antiga
--
-- UPDATE no PostgreSQL não sobrescreve a linha: grava uma versão nova e deixa
-- a antiga no heap, com a entrada dela em cada índice, enquanto alguma
-- transação ainda puder enxergá-la. Só depois disso o VACUUM pode remover.
--
-- Parte 1, duas sessões: A lê com um snapshot antigo, B atualiza; cada uma vê
-- a sua versão, e o VACUUM não remove a antiga enquanto A não termina.
-- Parte 2, o custo em espaço: atualizar as 100 mil linhas de uma tabela dobra
-- o heap e o índice; o VACUUM não devolve o espaço ao sistema, libera para
-- as próximas versões.
--
-- Rodar: tools/run src/indexing/postgres_indexing/postgresql/06_mvcc_keeps_old_versions.sql

-- @setup
CREATE EXTENSION IF NOT EXISTS pageinspect;
CREATE EXTENSION IF NOT EXISTS pgstattuple;
DROP TABLE IF EXISTS pgidx_people;
CREATE TABLE pgidx_people (
    id    bigint PRIMARY KEY,
    email text   NOT NULL,
    city  text   NOT NULL
);
CREATE INDEX pgidx_people_email ON pgidx_people (email);
INSERT INTO pgidx_people VALUES
    (10, 'ana@example.com',  'Recife'),
    (20, 'bia@example.com',  'Lisboa'),
    (30, 'caio@example.com', 'Porto');

-- @A [valor bia@example.com]  A abre uma transação REPEATABLE READ e lê a linha 20, em (0,2)
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT email, ctid FROM pgidx_people WHERE id = 20;

-- @B [linhas 1]  B atualiza a mesma linha e confirma; ninguém espera ninguém
UPDATE pgidx_people SET email = 'bia@new.example.com' WHERE id = 20;

-- @B [valor bia@new.example.com]  B, e qualquer transação nova, vê a versão nova, em (0,4)
SELECT email, ctid FROM pgidx_people WHERE id = 20;

-- @A [valor bia@example.com]  A continua lendo a versão antiga, em (0,2): ela não foi apagada
SELECT email, ctid FROM pgidx_people WHERE id = 20;

-- @B [valor 1]  no heap: 3 versões vivas e 1 morta
SELECT dead_tuple_count, tuple_count FROM pgstattuple('pgidx_people');

-- @B [valor 4]  no índice da PK: 4 entradas para 3 linhas
SELECT count(*) AS entries FROM bt_page_items('pgidx_people_pkey', 1);

-- @B  o VACUUM avisa "1 are dead but not yet removable": A ainda precisa da versão antiga
VACUUM (VERBOSE) pgidx_people;

-- @B [valor 1]
SELECT dead_tuple_count, tuple_count FROM pgstattuple('pgidx_people');

-- @B [valor 4]
SELECT count(*) AS entries FROM bt_page_items('pgidx_people_pkey', 1);

-- @A  A termina; ninguém mais enxerga a versão antiga
COMMIT;

-- @B
VACUUM pgidx_people;

-- @B [valor 0]  agora sim a versão antiga saiu do heap
SELECT dead_tuple_count, tuple_count FROM pgstattuple('pgidx_people');

-- @B [valor 3]  e a entrada dela saiu do índice
SELECT count(*) AS entries FROM bt_page_items('pgidx_people_pkey', 1);

-- Parte 2: o custo em espaço, com 100 mil linhas.
-- @setup
DROP TABLE IF EXISTS pgidx_versions;
CREATE TABLE pgidx_versions (
    id      bigint PRIMARY KEY,
    counter int    NOT NULL,
    pad     text   NOT NULL
) WITH (autovacuum_enabled = false);
INSERT INTO pgidx_versions SELECT n, 0, repeat('x', 60) FROM generate_series(1, 100000) AS n;
VACUUM (ANALYZE) pgidx_versions;

-- @B [valor 1334]  antes: páginas do heap e do índice da PK
SELECT pg_relation_size('pgidx_versions') / 8192 AS heap_pages,
       pg_relation_size('pgidx_versions_pkey') / 8192 AS index_pages;

-- @B [linhas 100000]  atualiza todas as linhas (a PK não muda)
UPDATE pgidx_versions SET counter = counter + 1;

-- @B [valor 100000]  cada linha ficou com duas versões no heap
SELECT dead_tuple_count, tuple_count FROM pgstattuple('pgidx_versions');

-- @B [valor 2667]  o heap dobrou, e o índice da PK também
SELECT pg_relation_size('pgidx_versions') / 8192 AS heap_pages,
       pg_relation_size('pgidx_versions_pkey') / 8192 AS index_pages;

-- @B
VACUUM pgidx_versions;

-- @B [valor 0]  as versões mortas saíram...
SELECT dead_tuple_count, round(free_percent) AS free_percent FROM pgstattuple('pgidx_versions');

-- @B [valor 2667]  ...mas os arquivos não encolheram: o espaço ficou livre para reuso
SELECT pg_relation_size('pgidx_versions') / 8192 AS heap_pages,
       pg_relation_size('pgidx_versions_pkey') / 8192 AS index_pages;

-- @B [linhas 100000]  outra rodada de UPDATE em todas as linhas
UPDATE pgidx_versions SET counter = counter + 1;

-- @B [valor 2667]  o heap não cresceu: as versões novas ocuparam o espaço liberado
SELECT pg_relation_size('pgidx_versions') / 8192 AS heap_pages,
       pg_relation_size('pgidx_versions_pkey') / 8192 AS index_pages;
