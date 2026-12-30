-- Indexação no PostgreSQL · PostgreSQL · 01: todo índice aponta para o heap pelo TID
--
-- O ctid de uma linha é o endereço físico dela no heap: (página, posição).
-- Cada entrada de cada índice guarda um ctid, inclusive no índice da PK.
-- Por isso um UPDATE que cria a versão nova da linha em outro endereço
-- precisa de uma entrada nova em TODOS os índices, mesmo nos de colunas que
-- não mudaram. As duas exceções medidas aqui: o UPDATE que não toca coluna
-- indexada e cabe na mesma página (HOT), e o DELETE, que deixa os índices
-- para o VACUUM.
--
-- Tabela de 3 linhas: o heap e cada índice cabem numa página, e dá para
-- ler tudo com pageinspect. Uma sessão só.
--
-- Rodar: tools/run src/indexing/postgres_indexing/postgresql/01_tid_points_to_heap.sql

-- @setup
CREATE EXTENSION IF NOT EXISTS pageinspect;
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
-- O que um índice guarda: para cada entrada da página folha (bloco 1), o TID
-- apontado e a linha viva que mora nesse endereço (vazio = não há linha viva lá).
CREATE OR REPLACE FUNCTION pgidx_index_entries(index_name text)
RETURNS TABLE (entry int, points_to tid, id bigint, email text) AS $$
    SELECT i.itemoffset::int, i.htid, p.id, p.email
    FROM bt_page_items(index_name, 1) AS i
    LEFT JOIN pgidx_people AS p ON p.ctid = i.htid
    ORDER BY i.itemoffset;
$$ LANGUAGE sql;

-- @A [linhas 3]  ctid = (página, posição) no heap; a PK é só mais uma coluna
SELECT ctid, id, email, city FROM pgidx_people ORDER BY id;

-- @A [linhas 3]  o índice de email guarda o TID de cada linha, não a PK
SELECT * FROM pgidx_index_entries('pgidx_people_email');

-- @A [linhas 3]  o índice da PK guarda a mesma coisa: aponta para o heap
SELECT * FROM pgidx_index_entries('pgidx_people_pkey');

-- UPDATE numa coluna indexada. A PK não muda; o endereço muda.
-- @A [linhas 1]  a linha 20 saiu de (0,2) e foi para (0,4)
UPDATE pgidx_people SET email = 'bia@new.example.com' WHERE id = 20 RETURNING id, ctid, email;

-- @A [valor 4]  o índice de email ganhou uma entrada para a versão nova
SELECT count(*) AS entries FROM bt_page_items('pgidx_people_email', 1);

-- @A [valor 4]  e o da PK também, embora o id continue 20: o TID mudou
SELECT count(*) AS entries FROM bt_page_items('pgidx_people_pkey', 1);

-- @A [linhas 4]  duas entradas para a mesma PK: (0,2) é a versão antiga, que continua no heap
SELECT * FROM pgidx_index_entries('pgidx_people_pkey');

-- UPDATE numa coluna sem índice, com espaço na mesma página: HOT.
-- @A [linhas 1]  a linha 30 saiu de (0,3) e foi para (0,5)
UPDATE pgidx_people SET city = 'Braga' WHERE id = 30 RETURNING id, ctid, city;

-- @A [valor 4]  nenhum índice recebeu entrada: continuam 4 no de email
SELECT count(*) AS entries FROM bt_page_items('pgidx_people_email', 1);

-- @A [valor 4]  e 4 no da PK
SELECT count(*) AS entries FROM bt_page_items('pgidx_people_pkey', 1);

-- @A [linhas 1]  o índice continua apontando o id 30 para (0,3); no heap, (0,3) aponta para (0,5)
SELECT lp AS heap_position, t_ctid AS next_version, (t_infomask2 & 16384) <> 0 AS hot_updated
FROM heap_page_items(get_raw_page('pgidx_people', 0))
WHERE lp = 3 AND t_ctid = '(0,5)';

-- DELETE: marca a linha no heap e não mexe em índice nenhum.
-- @A [linhas 1]
DELETE FROM pgidx_people WHERE id = 10;

-- @A [valor 4]  a entrada do id 10 continua no índice da PK
SELECT count(*) AS entries FROM bt_page_items('pgidx_people_pkey', 1);

-- VACUUM: é ele que tira dos índices as entradas das versões mortas.
-- @A
VACUUM pgidx_people;

-- @A [valor 2]  sobraram as entradas das duas linhas vivas, 20 e 30
SELECT count(*) AS entries FROM bt_page_items('pgidx_people_pkey', 1);

-- @A [valor 2]
SELECT count(*) AS entries FROM bt_page_items('pgidx_people_email', 1);

-- @A [linhas 1]  o índice da PK ainda guarda (0,3) para o id 30...
SELECT itemoffset AS entry, htid AS points_to FROM bt_page_items('pgidx_people_pkey', 1) WHERE htid = '(0,3)';

-- @A [linhas 1]  ...a linha mora em (0,5)...
SELECT ctid, id, city FROM pgidx_people WHERE id = 30 AND ctid = '(0,5)';

-- @A [linhas 1]  ...e a posição 3 do heap virou um redirecionamento para a 5
SELECT lp AS heap_position, lp_off AS redirects_to
FROM heap_page_items(get_raw_page('pgidx_people', 0))
WHERE lp = 3 AND lp_flags = 2 AND lp_off = 5;
