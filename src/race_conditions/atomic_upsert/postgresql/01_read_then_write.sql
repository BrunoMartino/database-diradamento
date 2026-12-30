-- Upsert atômico · PostgreSQL · 01: ler, depois inserir ou atualizar
--
-- O contador de visitas feito "na mão": consulta a linha; se não existe,
-- INSERT com 1; se existe, UPDATE com o valor lido + 1. Há duas corridas
-- aqui. Na criação, as duas requisições não acham a linha e as duas
-- inserem: uma recebe 23505. Na atualização, as duas leem o mesmo valor e
-- uma visita some (lost update).
--
-- Rodar: tools/run src/race_conditions/atomic_upsert/postgresql/01_read_then_write.sql

-- @setup
DROP TABLE IF EXISTS page_views;
CREATE TABLE page_views (
    page_url   text PRIMARY KEY,
    view_count int  NOT NULL
);

-- A corrida na criação.
-- @A [linhas 0]  A consulta: a página ainda não tem contador
SELECT view_count FROM page_views WHERE page_url = '/home';

-- @B [linhas 0]  B consulta: também não
SELECT view_count FROM page_views WHERE page_url = '/home';

-- @A [linhas 1]
INSERT INTO page_views (page_url, view_count) VALUES ('/home', 1);

-- @B [erro 23505]  B decidiu inserir com base numa ausência que já não vale
INSERT INTO page_views (page_url, view_count) VALUES ('/home', 1);

-- A corrida na atualização.
-- @A [valor 1]
SELECT view_count FROM page_views WHERE page_url = '/home';

-- @B [valor 1]
SELECT view_count FROM page_views WHERE page_url = '/home';

-- @A [linhas 1]  1 + 1
UPDATE page_views SET view_count = 2 WHERE page_url = '/home';

-- @B [linhas 1]  também 1 + 1
UPDATE page_views SET view_count = 2 WHERE page_url = '/home';

-- @check [valor 2]  quatro visitas (uma delas com erro), contador em 2
SELECT view_count FROM page_views WHERE page_url = '/home';

-- 50 visitas simultâneas numa página sem contador.
-- @setup
CREATE OR REPLACE FUNCTION count_view_naive(p_url text) RETURNS text AS $$
DECLARE
    v_count int;
BEGIN
    SELECT view_count INTO v_count FROM page_views WHERE page_url = p_url;
    PERFORM pg_sleep(0.02);  -- a aplicação trabalhando entre ler e gravar
    IF v_count IS NULL THEN
        INSERT INTO page_views (page_url, view_count) VALUES (p_url, 1);
        RETURN 'inserted';
    END IF;
    UPDATE page_views SET view_count = v_count + 1 WHERE page_url = p_url;
    RETURN 'updated';
END;
$$ LANGUAGE plpgsql;

-- @paralelo 50 [erro 23505]  a maioria falha tentando criar a mesma linha
SELECT count_view_naive('/pricing');

-- @check [valor <50]  50 visitas, e o contador ficou longe de 50
SELECT view_count FROM page_views WHERE page_url = '/pricing';
