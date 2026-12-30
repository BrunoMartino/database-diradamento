-- Upsert atômico · MySQL · 02: INSERT ... ON DUPLICATE KEY UPDATE
--
-- O equivalente do ON CONFLICT DO UPDATE. Um comando só, sem leitura
-- prévia: tenta inserir; se a chave (primária ou única) já existe,
-- atualiza a linha existente. Diferenças para o PostgreSQL: não se diz
-- qual chave é a do conflito (vale qualquer índice único da tabela), não
-- há RETURNING, e "linhas afetadas" vem 1 quando inseriu e 2 quando
-- atualizou. Sem nenhum índice único, o comando só insere.
--
-- Rodar: tools/run src/race_conditions/atomic_upsert/mysql/02_on_duplicate_key_update.sql

-- @setup
DROP TABLE IF EXISTS page_views;
CREATE TABLE page_views (
    page_url    VARCHAR(100) PRIMARY KEY,
    view_count  INT NOT NULL,
    last_viewer VARCHAR(50)
) ENGINE = InnoDB;

-- @A [linhas 1]  a chave não existe: inseriu (1 linha afetada)
INSERT INTO page_views (page_url, view_count) VALUES ('/home', 1)
ON DUPLICATE KEY UPDATE view_count = view_count + 1;

-- @A [linhas 2]  a chave existe: atualizou (2 linhas afetadas)
INSERT INTO page_views (page_url, view_count) VALUES ('/home', 1)
ON DUPLICATE KEY UPDATE view_count = view_count + 1;

-- @A [valor 2]
SELECT view_count FROM page_views WHERE page_url = '/home';

-- @A [linhas 2]  o alias (AS new) dá acesso aos valores que o INSERT tentou gravar
INSERT INTO page_views (page_url, view_count, last_viewer) VALUES ('/home', 1, 'ana') AS new
ON DUPLICATE KEY UPDATE view_count = page_views.view_count + 1, last_viewer = new.last_viewer;

-- @A [valor ana]
SELECT last_viewer FROM page_views WHERE page_url = '/home';

-- Duas transações criando a mesma chave ao mesmo tempo.
-- @A [linhas 1]  A insere '/docs' e ainda não confirmou
START TRANSACTION;
INSERT INTO page_views (page_url, view_count) VALUES ('/docs', 1)
ON DUPLICATE KEY UPDATE view_count = view_count + 1;

-- @B [bloqueia, depois linhas 2]  B espera a linha de A; depois do COMMIT, atualiza
INSERT INTO page_views (page_url, view_count) VALUES ('/docs', 1)
ON DUPLICATE KEY UPDATE view_count = view_count + 1;

-- @A
COMMIT;

-- @check [valor 2]
SELECT view_count FROM page_views WHERE page_url = '/docs';

-- 50 visitas simultâneas numa página sem contador.
-- @paralelo 50 [ok 50]  nenhum erro
INSERT INTO page_views (page_url, view_count) VALUES ('/pricing', 1)
ON DUPLICATE KEY UPDATE view_count = view_count + 1;

-- @check [valor 50]  e o contador fecha
SELECT view_count FROM page_views WHERE page_url = '/pricing';

-- O conflito vale para QUALQUER índice único. Aqui a chave primária é nova, mas o slug já existe.
-- @setup
DROP TABLE IF EXISTS page_views_two_keys;
CREATE TABLE page_views_two_keys (
    page_url   VARCHAR(100) PRIMARY KEY,
    slug       VARCHAR(50) NOT NULL,
    view_count INT NOT NULL,
    UNIQUE KEY page_views_slug_key (slug)
) ENGINE = InnoDB;
INSERT INTO page_views_two_keys (page_url, slug, view_count) VALUES ('/home', 'home', 10);

-- @A [linhas 2]  o INSERT era de '/landing': 2 linhas afetadas, ou seja, atualizou alguma coisa
INSERT INTO page_views_two_keys (page_url, slug, view_count) VALUES ('/landing', 'home', 1)
ON DUPLICATE KEY UPDATE view_count = view_count + 1;

-- @A [valor 11]  atualizou a linha de '/home', que tinha o mesmo slug
SELECT view_count FROM page_views_two_keys WHERE page_url = '/home';

-- @A [valor 0]  e '/landing' não existe
SELECT count(*) FROM page_views_two_keys WHERE page_url = '/landing';

-- Sem chave primária nem índice único não há conflito: o mesmo comando só insere.
-- @setup
DROP TABLE page_views_two_keys;
DROP TABLE IF EXISTS page_views_no_key;
CREATE TABLE page_views_no_key (page_url VARCHAR(100) NOT NULL, view_count INT NOT NULL) ENGINE = InnoDB;

-- @A [linhas 1]
INSERT INTO page_views_no_key (page_url, view_count) VALUES ('/home', 1)
ON DUPLICATE KEY UPDATE view_count = view_count + 1;
INSERT INTO page_views_no_key (page_url, view_count) VALUES ('/home', 1)
ON DUPLICATE KEY UPDATE view_count = view_count + 1;

-- @A [valor 2]  duas linhas para a mesma página, cada uma com contador 1
SELECT count(*) FROM page_views_no_key WHERE page_url = '/home';

-- @setup
DROP TABLE page_views_no_key;
