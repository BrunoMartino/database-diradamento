-- Chave única e concorrência · MySQL · 02: escrita não commitada e invisível
--
-- Duas transações abertas. A insere o id 2 e não commita. B não enxerga
-- essa linha (se enxergasse, seria dirty read), mas ao inserir o MESMO id
-- o InnoDB congela B, sem devolver erro nem sucesso, até A terminar:
--   A dá COMMIT   -> B acorda com erro de chave duplicada (1062)
--   A dá ROLLBACK -> B acorda com sucesso
-- B espera um lock compartilhado no registro que A inseriu (S,REC_NOT_GAP
-- em performance_schema.data_locks). Esse lock compartilhado tem uma
-- consequência que o PostgreSQL não tem: se houver MAIS de uma transação
-- na fila e a primeira der ROLLBACK, todas ganham o lock compartilhado,
-- todas querem promovê-lo para inserir, e o InnoDB resolve o ciclo
-- abortando as que sobram com deadlock (1213), não com 1062.
--
-- Rodar: tools/run src/race_conditions/unique_key_concurrency/mysql/02_uncommitted_key.sql

-- @setup
DROP TABLE IF EXISTS tickets;
CREATE TABLE tickets (
    id    INT PRIMARY KEY,
    owner VARCHAR(50) NOT NULL
) ENGINE = InnoDB;
INSERT INTO tickets (id, owner) VALUES (1, 'ana');

-- Primeira rodada: quem chegou primeiro confirma.
-- @A [linhas 1]  A insere o id 2 e não commita
START TRANSACTION;
INSERT INTO tickets (id, owner) VALUES (2, 'ana');

-- @A [valor 1]  A enxerga o próprio insert
SELECT count(*) FROM tickets WHERE id = 2;

-- @B [valor 0]  B abre a transação, insere um id que ninguém disputa e não enxerga a linha de A
START TRANSACTION;
INSERT INTO tickets (id, owner) VALUES (50, 'bia');
SELECT count(*) FROM tickets WHERE id = 2;

-- @B [bloqueia, depois erro 1062]  mesmo sem enxergar, B não pode inserir o mesmo id: fica congelada
INSERT INTO tickets (id, owner) VALUES (2, 'bia');

-- @monitor [valor WAITING]  o que B espera: um lock compartilhado no registro de A
SELECT lock_status, lock_mode, lock_data FROM performance_schema.data_locks
WHERE object_name = 'tickets' AND lock_status = 'WAITING';

-- @A  A confirma: o id 2 é dela, B acorda com chave duplicada
COMMIT;

-- @B [valor 1]  no MySQL o erro desfez só o INSERT que falhou: a transação de B continua aberta, com o id 50
SELECT count(*) FROM tickets WHERE id = 50;

-- @B  é B quem decide o que fazer com o resto: aqui, desiste
ROLLBACK;

-- Segunda rodada: quem chegou primeiro desiste.
-- @A [linhas 1]
START TRANSACTION;
INSERT INTO tickets (id, owner) VALUES (3, 'ana');

-- @B [bloqueia, depois linhas 1]  B congela do mesmo jeito
START TRANSACTION;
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
DROP PROCEDURE IF EXISTS hold_then_give_up;

-- @setup [bloco]
CREATE PROCEDURE hold_then_give_up(IN p_id INT)
BEGIN
    START TRANSACTION;
    INSERT INTO tickets (id, owner) VALUES (p_id, 'ana');
    DO SLEEP(3);
    ROLLBACK;
END

-- @A [bloqueia, depois linhas 0]  A segura o id 4 sem commitar
CALL hold_then_give_up(4);

-- @paralelo 5 [ok 1, erro 1213]  A desiste: uma fica com a chave, as outras recebem deadlock, não 1062
INSERT INTO tickets (id, owner) VALUES (4, 'cliente');

-- @check [valor 1]  continua existindo uma linha só com o id 4
SELECT count(*) FROM tickets WHERE id = 4;
