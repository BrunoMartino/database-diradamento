-- Upsert atômico · PostgreSQL · 04: upsert em REPEATABLE READ
--
-- No nível padrão (READ COMMITTED) o upsert sempre conclui: insere,
-- atualiza ou não faz nada. Em REPEATABLE READ ele pode topar com uma
-- linha que existe mas foi criada depois do snapshot da transação. O
-- PostgreSQL não atualiza nem ignora uma linha que a transação não pode
-- ver: tanto DO UPDATE quanto DO NOTHING falham com 40001, e a transação
-- tem de ser repetida do início.
--
-- Rodar: tools/run src/race_conditions/atomic_upsert/postgresql/04_snapshot_isolation.sql

-- @setup
DROP TABLE IF EXISTS page_views;
CREATE TABLE page_views (
    page_url   text PRIMARY KEY,
    view_count int  NOT NULL
);

-- @A [valor 0]  a primeira consulta de A fixa o snapshot: tabela vazia
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT count(*) FROM page_views;

-- @B [linhas 1]  B cria o contador de '/home' e confirma
INSERT INTO page_views (page_url, view_count) VALUES ('/home', 1)
ON CONFLICT (page_url) DO UPDATE SET view_count = page_views.view_count + 1;

-- @A [erro 40001]  o upsert de A acha a linha de B, que o snapshot de A não enxerga
INSERT INTO page_views (page_url, view_count) VALUES ('/home', 1)
ON CONFLICT (page_url) DO UPDATE SET view_count = page_views.view_count + 1;

-- @A
ROLLBACK;

-- @A [valor 2]  repetida do início, a transação enxerga a linha e incrementa
BEGIN ISOLATION LEVEL REPEATABLE READ;
INSERT INTO page_views (page_url, view_count) VALUES ('/home', 1)
ON CONFLICT (page_url) DO UPDATE SET view_count = page_views.view_count + 1
RETURNING view_count;

-- @A
COMMIT;

-- O mesmo com DO NOTHING.
-- @A [valor 1]  snapshot de A: só '/home'
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT count(*) FROM page_views;

-- @B [linhas 1]
INSERT INTO page_views (page_url, view_count) VALUES ('/docs', 1);

-- @A [erro 40001]  DO NOTHING também falha: o conflito é com uma linha fora do snapshot
INSERT INTO page_views (page_url, view_count) VALUES ('/docs', 1)
ON CONFLICT (page_url) DO NOTHING;

-- @A
ROLLBACK;

-- @A [linhas 0]  no nível padrão, o mesmo comando só não faz nada
INSERT INTO page_views (page_url, view_count) VALUES ('/docs', 1)
ON CONFLICT (page_url) DO NOTHING;
