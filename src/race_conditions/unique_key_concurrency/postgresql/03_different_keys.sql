-- Chave única e concorrência · PostgreSQL · 03: chaves diferentes não esperam
--
-- A disputa é pela chave, não pela tabela. Com as duas transações abertas,
-- A insere o id 4 e B insere o id 3: nenhuma espera a outra e as duas
-- commitam. Com 20 conexões inserindo ids diferentes ao mesmo tempo, as 20
-- passam.
--
-- Rodar: tools/run src/race_conditions/unique_key_concurrency/postgresql/03_different_keys.sql

-- @setup
DROP TABLE IF EXISTS tickets;
CREATE TABLE tickets (
    id    int  PRIMARY KEY,
    owner text NOT NULL
);
INSERT INTO tickets (id, owner) VALUES (1, 'ana'), (2, 'bia');

-- @A [linhas 1]  A insere o id 4 e não commita
BEGIN;
INSERT INTO tickets (id, owner) VALUES (4, 'ana');

-- @B [linhas 1]  B insere o id 3 com A ainda aberta: passa na hora, sem esperar
BEGIN;
INSERT INTO tickets (id, owner) VALUES (3, 'bia');

-- @B  B, que começou depois, pode até commitar antes
COMMIT;

-- @A
COMMIT;

-- @check [valor 4]  as quatro linhas estão lá
SELECT count(*) FROM tickets;

-- 20 conexões, cada uma com um id diferente (a sequence entrega um número por chamada).
-- @setup
DROP SEQUENCE IF EXISTS ticket_numbers;
CREATE SEQUENCE ticket_numbers START 100;

-- @paralelo 20 [ok 20, afetadas 20]  nenhuma espera, nenhum erro
INSERT INTO tickets (id, owner) VALUES (nextval('ticket_numbers'), 'cliente');

-- @check [valor 24]
SELECT count(*) FROM tickets;
