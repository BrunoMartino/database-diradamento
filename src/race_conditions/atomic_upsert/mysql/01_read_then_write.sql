-- Upsert atômico · MySQL · 01: ler, depois inserir ou atualizar
--
-- O contador de visitas feito "na mão": consulta a linha; se não existe,
-- INSERT com 1; se existe, UPDATE com o valor lido + 1. Há duas corridas
-- aqui. Na criação, as duas requisições não acham a linha e as duas
-- inserem: uma recebe 1062. Na atualização, as duas leem o mesmo valor e
-- uma visita some (lost update).
--
-- Rodar: tools/run src/race_conditions/atomic_upsert/mysql/01_read_then_write.sql

-- @setup
DROP TABLE IF EXISTS page_views;
CREATE TABLE page_views (
    page_url   VARCHAR(100) PRIMARY KEY,
    view_count INT NOT NULL
) ENGINE = InnoDB;

-- A corrida na criação.
-- @A [linhas 0]  A consulta: a página ainda não tem contador
SELECT view_count FROM page_views WHERE page_url = '/home';

-- @B [linhas 0]  B consulta: também não
SELECT view_count FROM page_views WHERE page_url = '/home';

-- @A [linhas 1]
INSERT INTO page_views (page_url, view_count) VALUES ('/home', 1);

-- @B [erro 1062]  B decidiu inserir com base numa ausência que já não vale
INSERT INTO page_views (page_url, view_count) VALUES ('/home', 1);

-- A corrida na atualização.
-- @A [valor 1]
SELECT view_count FROM page_views WHERE page_url = '/home';

-- @B [valor 1]
SELECT view_count FROM page_views WHERE page_url = '/home';

-- @A [linhas 1]  1 + 1
UPDATE page_views SET view_count = 2 WHERE page_url = '/home';

-- @B [linhas 0]  também 1 + 1 (o MySQL conta 0 linhas afetadas porque o valor já era 2)
UPDATE page_views SET view_count = 2 WHERE page_url = '/home';

-- @check [valor 2]  quatro visitas (uma delas com erro), contador em 2
SELECT view_count FROM page_views WHERE page_url = '/home';

-- 50 visitas simultâneas numa página sem contador.
-- @setup
DROP PROCEDURE IF EXISTS count_view_naive;

-- @setup [bloco]
CREATE PROCEDURE count_view_naive(IN p_url VARCHAR(100))
BEGIN
    DECLARE v_count INT DEFAULT NULL;
    SELECT view_count INTO v_count FROM page_views WHERE page_url = p_url;
    DO SLEEP(0.02);  -- a aplicação trabalhando entre ler e gravar
    IF v_count IS NULL THEN
        INSERT INTO page_views (page_url, view_count) VALUES (p_url, 1);
        SELECT 'inserted' AS result;
    ELSE
        UPDATE page_views SET view_count = v_count + 1 WHERE page_url = p_url;
        SELECT 'updated' AS result;
    END IF;
END

-- @paralelo 50 [erro 1062]  a maioria falha tentando criar a mesma linha
CALL count_view_naive('/pricing');

-- @check [valor <50]  50 visitas, e o contador ficou longe de 50
SELECT view_count FROM page_views WHERE page_url = '/pricing';
