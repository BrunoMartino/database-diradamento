-- Chave única e concorrência · PostgreSQL · 02: escrita não commitada e invisível
--
-- Duas transações abertas. A insere o id 2 e não commita. B não enxerga
-- essa linha (se enxergasse, seria dirty read), mas ao inserir o MESMO id
-- o PostgreSQL congela B, sem devolver erro nem sucesso, até A terminar:
--   A dá COMMIT   -> B acorda com erro de chave duplicada (23505)
--   A dá ROLLBACK -> B acorda com sucesso
-- A espera não é por um lock pedido pela aplicação: B espera o fim da
-- transação de A (em pg_locks, um ShareLock no transactionid de A). Com
-- várias transações na fila da mesma chave, quando a primeira desiste uma
-- delas vence e as outras recebem 23505.
--
-- Rodar: tools/run src/race_conditions/unique_key_concurrency/postgresql/02_uncommitted_key.sql

-- @setup
DROP TABLE IF EXISTS tickets;
CREATE TABLE tickets (
    id    int  PRIMARY KEY,
    owner text NOT NULL
);
INSERT INTO tickets (id, owner) VALUES (1, 'ana');

-- Primeira rodada: quem chegou primeiro confirma.
-- @A [linhas 1]  A insere o id 2 e não commita
BEGIN;
INSERT INTO tickets (id, owner) VALUES (2, 'ana');

-- @A [valor 1]  A enxerga o próprio insert
SELECT count(*) FROM tickets WHERE id = 2;

-- @B [valor 0]  B não enxerga a linha de A: READ COMMITTED não lê o que não foi commitado
BEGIN;
SELECT count(*) FROM tickets WHERE id = 2;

-- @B [bloqueia, depois erro 23505]  mesmo sem enxergar, B não pode inserir o mesmo id: fica congelada
INSERT INTO tickets (id, owner) VALUES (2, 'bia');

-- @monitor [valor transactionid]  o que B espera: o fim da transação de A
SELECT locktype, mode, granted FROM pg_locks WHERE NOT granted;

-- @A  A confirma: o id 2 é dela, B acorda com chave duplicada
COMMIT;

-- @B [erro 25P02]  o erro abortou a transação de B inteira: nem um SELECT passa
SELECT count(*) FROM tickets;

-- @B  só resta ROLLBACK, e tentar de novo com outro id
ROLLBACK;

-- Segunda rodada: quem chegou primeiro desiste.
-- @A [linhas 1]
BEGIN;
INSERT INTO tickets (id, owner) VALUES (3, 'ana');

-- @B [bloqueia, depois linhas 1]  B congela do mesmo jeito
BEGIN;
INSERT INTO tickets (id, owner) VALUES (3, 'bia');

-- @A  A desiste: a chave fica livre e o insert de B entra
ROLLBACK;

-- @B
COMMIT;

-- @check [valor bia]  o id 3 ficou com quem esperou
SELECT owner FROM tickets WHERE id = 3;

-- Terceira rodada: cinco conexões na fila da mesma chave, e a primeira
-- desiste. A procedure insere o id 4, segura a transação por 3 s e dá
-- ROLLBACK.
-- @setup
CREATE OR REPLACE PROCEDURE hold_then_give_up(p_id int) AS $$
BEGIN
    INSERT INTO tickets (id, owner) VALUES (p_id, 'ana');
    PERFORM pg_sleep(3);
    ROLLBACK;
END;
$$ LANGUAGE plpgsql;

-- @A [bloqueia]  A segura o id 4 sem commitar
CALL hold_then_give_up(4);

-- @paralelo 5 [ok 1, erro 23505]  A desiste: uma fica com a chave, as outras recebem chave duplicada
INSERT INTO tickets (id, owner) VALUES (4, 'cliente');

-- @check [valor 1]  continua existindo uma linha só com o id 4
SELECT count(*) FROM tickets WHERE id = 4;
