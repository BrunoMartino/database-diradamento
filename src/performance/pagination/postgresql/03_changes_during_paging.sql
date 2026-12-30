-- Paginação · PostgreSQL · 03: DELETE e INSERT no meio da paginação
--
-- Offset conta posições, e posição muda quando a tabela muda. Entre a
-- página 1 e a página 2:
--   um DELETE numa linha já vista puxa todas uma posição para cima: uma
--     linha que estava na página 2 sobe para a página 1 e nunca é lida;
--   um INSERT no topo (feed do mais novo para o mais antigo) empurra todas
--     uma posição para baixo: a última da página 1 volta na página 2.
-- Cursor guarda o valor da última linha vista, não a posição, e não sofre
-- de nenhum dos dois.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/pagination/postgresql/03_changes_during_paging.sql

-- @setup  guarda o post que vai ser apagado, para devolver no fim
DROP TABLE IF EXISTS posts_backup;
CREATE TABLE posts_backup AS SELECT * FROM posts WHERE id = 5;

-- @A [linhas 10]  página 1 por offset: ids de 1 a 10
SELECT id FROM posts ORDER BY id LIMIT 10 OFFSET 0;

-- @B [linhas 1]  enquanto A lê a página 1, alguém apaga o post 5
DELETE FROM posts WHERE id = 5;

-- @A [valor 12]  página 2 por offset começa no 12: o post 11 subiu para a página 1 e ficou sem ser lido
SELECT id FROM posts ORDER BY id LIMIT 10 OFFSET 10;

-- @A [valor 11]  página 2 por cursor (o último id visto foi 10) começa no 11
SELECT id FROM posts WHERE id > 10 ORDER BY id LIMIT 10;

-- @A [valor 1000000]  agora um feed do mais novo para o mais antigo; página 1 por offset: de 1000000 a 999991
SELECT id FROM posts ORDER BY id DESC LIMIT 10 OFFSET 0;

-- @B [linhas 1]  chega um post novo
INSERT INTO posts (id, author_id, title, body, created_at)
VALUES (1000001, 1, 'Post 1000001', repeat('x', 128), '2027-11-26 10:40:00');

-- @A [valor 999991]  página 2 por offset começa no 999991, que já tinha vindo na página 1
SELECT id FROM posts ORDER BY id DESC LIMIT 10 OFFSET 10;

-- @A [valor 999990]  página 2 por cursor (o último id visto foi 999991) começa no 999990, sem repetir
SELECT id FROM posts WHERE id < 999991 ORDER BY id DESC LIMIT 10;

-- @setup  devolve a tabela ao estado da carga
DELETE FROM posts WHERE id = 1000001;
INSERT INTO posts SELECT * FROM posts_backup;
DROP TABLE posts_backup;

-- @check [valor 1000000]
SELECT count(*) FROM posts;
