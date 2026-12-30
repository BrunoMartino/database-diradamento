-- Atomicidade · PostgreSQL · 03: lote com falha parcial
--
-- Dados que não são estoque, carga, dinheiro nem documento fiscal podem
-- entrar em lote, onde a falha de um item não mata o lote. A regra: cada
-- item tem até 3 tentativas; se as 3 falham, o erro vai para um log e o
-- lote segue para o próximo item; no fim a resposta traz o total, os
-- sucessos, as falhas e o log de cada falha.
--
-- No PostgreSQL um erro aborta a transação inteira (exemplo 02), então
-- cada tentativa precisa de um savepoint. Em PL/pgSQL o bloco BEGIN ...
-- EXCEPTION cria esse savepoint sozinho: se a tentativa falha, o que ela
-- gravou é desfeito e o laço continua. Cada item aqui são dois INSERTs
-- (o contato e a etiqueta dele), para mostrar que o item continua sendo
-- tudo-ou-nada mesmo dentro de um lote que não é.
--
-- O lote de exemplo tem 6 itens:
--   1, 3, 6  entram na primeira tentativa
--   2        e-mail repetido: falha nas 3 tentativas (23505)
--   4        etiqueta inválida: o contato entra, a etiqueta falha (23514), o contato é desfeito
--   5        falha transitória simulada nas 2 primeiras tentativas, entra na terceira
--
-- Rodar: tools/run src/race_conditions/atomicity/postgresql/03_batch_partial_failure.sql

-- @setup
DROP TABLE IF EXISTS contact_tags;
DROP TABLE IF EXISTS contacts;
DROP TABLE IF EXISTS contact_import_items;
DROP TABLE IF EXISTS contact_import_errors;
CREATE TABLE contacts (
    email text PRIMARY KEY,
    name  text NOT NULL
);
CREATE TABLE contact_tags (
    email text NOT NULL REFERENCES contacts (email),
    tag   text NOT NULL CHECK (tag IN ('lead', 'customer', 'partner')),
    PRIMARY KEY (email, tag)
);
-- o lote que chegou: um item por linha; fail_first simula um erro transitório (timeout, deadlock)
CREATE TABLE contact_import_items (
    batch_id   int  NOT NULL,
    position   int  NOT NULL,
    email      text NOT NULL,
    name       text NOT NULL,
    tag        text NOT NULL,
    fail_first int  NOT NULL DEFAULT 0,
    PRIMARY KEY (batch_id, position)
);
-- o log de erro: uma linha por item que falhou as 3 tentativas
CREATE TABLE contact_import_errors (
    batch_id  int  NOT NULL,
    position  int  NOT NULL,
    attempts  int  NOT NULL,
    sqlstate  text NOT NULL,
    message   text NOT NULL
);
INSERT INTO contact_import_items (batch_id, position, email, name, tag, fail_first) VALUES
    (1, 1, 'ana@example.com',  'Ana',  'lead',     0),
    (1, 2, 'ana@example.com',  'Ana 2', 'lead',    0),
    (1, 3, 'bia@example.com',  'Bia',  'customer', 0),
    (1, 4, 'caio@example.com', 'Caio', 'vip',      0),
    (1, 5, 'dani@example.com', 'Dani', 'partner',  2),
    (1, 6, 'edu@example.com',  'Edu',  'lead',     0);

-- O lote ingênuo: um laço sem tratamento. O item 2 falha e leva tudo junto.
-- @app [erro 23505]  a falha de um item mata o lote todo
DO $$
DECLARE
    item contact_import_items;
BEGIN
    FOR item IN SELECT * FROM contact_import_items WHERE batch_id = 1 ORDER BY position LOOP
        INSERT INTO contacts (email, name) VALUES (item.email, item.name);
        INSERT INTO contact_tags (email, tag) VALUES (item.email, item.tag);
    END LOOP;
END;
$$;

-- @check [valor 0]  nem o item 1, que estava certo, ficou
SELECT count(*) FROM contacts;

-- O lote com falha parcial.
-- @setup
CREATE OR REPLACE FUNCTION run_contact_import(p_batch int)
RETURNS TABLE (total int, succeeded int, failed int) AS $$
DECLARE
    item       contact_import_items;
    v_attempt  int;
    v_done     boolean;
    v_sqlstate text;
    v_message  text;
BEGIN
    total := 0; succeeded := 0; failed := 0;
    FOR item IN SELECT * FROM contact_import_items WHERE batch_id = p_batch ORDER BY position LOOP
        total := total + 1;
        v_attempt := 0;
        v_done := false;
        WHILE NOT v_done AND v_attempt < 3 LOOP
            v_attempt := v_attempt + 1;
            BEGIN  -- savepoint implícito: se a tentativa falhar, o que ela gravou é desfeito
                IF v_attempt <= item.fail_first THEN
                    RAISE EXCEPTION 'falha transitória simulada';
                END IF;
                INSERT INTO contacts (email, name) VALUES (item.email, item.name);
                INSERT INTO contact_tags (email, tag) VALUES (item.email, item.tag);
                v_done := true;
            EXCEPTION WHEN OTHERS THEN
                v_sqlstate := SQLSTATE;
                v_message := SQLERRM;
            END;
        END LOOP;
        IF v_done THEN
            succeeded := succeeded + 1;
        ELSE
            failed := failed + 1;
            INSERT INTO contact_import_errors VALUES (p_batch, item.position, v_attempt, v_sqlstate, v_message);
        END IF;
    END LOOP;
    RETURN NEXT;
END;
$$ LANGUAGE plpgsql;

-- @app [valor 6]  a resposta do lote: total, sucessos e falhas
SELECT total, succeeded, failed FROM run_contact_import(1);

-- @app [linhas 2]  e o log de cada falha: item, tentativas e o último erro
SELECT position, attempts, sqlstate, message FROM contact_import_errors WHERE batch_id = 1 ORDER BY position;

-- @check [valor 4]  entraram os itens 1, 3, 5 e 6
SELECT count(*) FROM contacts;

-- @check [valor 3]  os dois itens que falharam gastaram as 3 tentativas
SELECT min(attempts) FROM contact_import_errors WHERE batch_id = 1;

-- @check [valor 0]  o item 4 é tudo-ou-nada: a etiqueta falhou, o contato dele foi desfeito
SELECT count(*) FROM contacts WHERE email = 'caio@example.com';

-- @check [valor 1]  o item 5 entrou na terceira tentativa, completo
SELECT count(*) FROM contact_tags WHERE email = 'dani@example.com';
