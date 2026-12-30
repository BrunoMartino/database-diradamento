-- Upsert atômico · MySQL · 04: REPLACE não é upsert
--
-- REPLACE INTO parece "insere ou atualiza", mas é "apaga e insere": a
-- linha antiga some inteira e entra uma nova só com as colunas informadas.
-- Para um contador, o valor acumulado se perde; qualquer coluna não
-- informada volta ao padrão; e o id AUTO_INCREMENT muda. O sinal está nas
-- linhas afetadas: 2 (um DELETE e um INSERT).
--
-- Rodar: tools/run src/race_conditions/atomic_upsert/mysql/04_replace_trap.sql

-- @setup
DROP TABLE IF EXISTS page_views;
CREATE TABLE page_views (
    id         BIGINT AUTO_INCREMENT PRIMARY KEY,
    page_url   VARCHAR(100) NOT NULL,
    view_count INT NOT NULL DEFAULT 1,
    title      VARCHAR(50),
    UNIQUE KEY page_views_url_key (page_url)
) ENGINE = InnoDB;
INSERT INTO page_views (page_url, view_count, title) VALUES ('/home', 41, 'Home');

-- @A [linhas 2]  "atualiza" a página: 2 linhas afetadas = apagou uma e inseriu outra
REPLACE INTO page_views (page_url, view_count) VALUES ('/home', 1);

-- @A [valor 1]  o contador não foi para 42: voltou para 1
SELECT view_count FROM page_views WHERE page_url = '/home';

-- @A [valor NULL]  a coluna que o REPLACE não citou perdeu o valor
SELECT title FROM page_views WHERE page_url = '/home';

-- @A [valor 2]  e a linha ganhou outro id: quem guardava o id antigo ficou com uma referência morta
SELECT id FROM page_views WHERE page_url = '/home';

-- @A [linhas 2]  o upsert de verdade mantém a linha e incrementa
INSERT INTO page_views (page_url, view_count) VALUES ('/home', 1)
ON DUPLICATE KEY UPDATE view_count = view_count + 1;

-- @A [valor 2]
SELECT view_count FROM page_views WHERE page_url = '/home';
