-- Upsert atômico · PostgreSQL · 02: INSERT ... ON CONFLICT DO UPDATE
--
-- Um comando só, sem leitura prévia: tenta inserir; se a chave já existe,
-- atualiza a linha existente. O incremento usa o valor da própria linha
-- (page_views.view_count + 1), não um valor lido antes. Se outra
-- transação está no meio de criar a mesma chave, o upsert espera ela
-- terminar e então atualiza. Exige uma constraint ou índice único na
-- coluna do conflito: sem isso o comando nem roda (42P10).
--
-- Rodar: tools/run src/race_conditions/atomic_upsert/postgresql/02_on_conflict_do_update.sql

-- @setup
DROP TABLE IF EXISTS page_views;
CREATE TABLE page_views (
    page_url    text PRIMARY KEY,
    view_count  int  NOT NULL,
    last_viewer text
);

-- @A [valor 1]  a chave não existe: o comando insere
INSERT INTO page_views (page_url, view_count) VALUES ('/home', 1)
ON CONFLICT (page_url) DO UPDATE SET view_count = page_views.view_count + 1
RETURNING view_count;

-- @A [valor 2]  a chave existe: o mesmo comando atualiza
INSERT INTO page_views (page_url, view_count) VALUES ('/home', 1)
ON CONFLICT (page_url) DO UPDATE SET view_count = page_views.view_count + 1
RETURNING view_count;

-- @A [valor ana]  EXCLUDED dá acesso aos valores que o INSERT tentou gravar
INSERT INTO page_views (page_url, view_count, last_viewer) VALUES ('/home', 1, 'ana')
ON CONFLICT (page_url) DO UPDATE
SET view_count = page_views.view_count + 1, last_viewer = EXCLUDED.last_viewer
RETURNING last_viewer;

-- Duas transações criando a mesma chave ao mesmo tempo.
-- @A [valor 1]  A insere '/docs' e ainda não confirmou
BEGIN;
INSERT INTO page_views (page_url, view_count) VALUES ('/docs', 1)
ON CONFLICT (page_url) DO UPDATE SET view_count = page_views.view_count + 1
RETURNING view_count;

-- @B [bloqueia, depois valor 2]  B não enxerga a linha de A, mas espera por ela; depois do COMMIT, atualiza
INSERT INTO page_views (page_url, view_count) VALUES ('/docs', 1)
ON CONFLICT (page_url) DO UPDATE SET view_count = page_views.view_count + 1
RETURNING view_count;

-- @A
COMMIT;

-- 50 visitas simultâneas numa página sem contador.
-- @paralelo 50 [ok 50, afetadas 50]  nenhum erro
INSERT INTO page_views (page_url, view_count) VALUES ('/pricing', 1)
ON CONFLICT (page_url) DO UPDATE SET view_count = page_views.view_count + 1;

-- @check [valor 50]  e o contador fecha
SELECT view_count FROM page_views WHERE page_url = '/pricing';

-- Sem índice único na coluna do conflito, não há upsert.
-- @setup
DROP TABLE IF EXISTS page_views_no_key;
CREATE TABLE page_views_no_key (page_url text NOT NULL, view_count int NOT NULL);

-- @A [erro 42P10]
INSERT INTO page_views_no_key (page_url, view_count) VALUES ('/home', 1)
ON CONFLICT (page_url) DO UPDATE SET view_count = page_views_no_key.view_count + 1;

-- @setup
DROP TABLE page_views_no_key;
