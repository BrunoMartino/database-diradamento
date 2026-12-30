-- Localidade espacial · PostgreSQL · 01: linhas vizinhas vêm na mesma página
--
-- O banco não lê linhas do disco, lê páginas de 8 kB, e é a página inteira que
-- fica no cache (shared buffers). Quem pede uma linha recebe as vizinhas de
-- página sem pagar outra leitura. Aqui, 100 linhas com ids seguidos ocupam 2
-- páginas da tabela; 100 linhas espalhadas (uma a cada 1000 ids) ocupam 100.
-- A linha "Buffers" do EXPLAIN (ANALYZE, BUFFERS) conta as páginas que a
-- consulta tocou, somando índice e tabela.
--
-- Rodar: tools/run src/cached_data/spatial_locality/postgresql/01_neighbors_share_page.sql

-- @setup
DROP TABLE IF EXISTS spatial_locality_rows;
CREATE TABLE spatial_locality_rows (id int PRIMARY KEY, payload text NOT NULL);
INSERT INTO spatial_locality_rows SELECT i, repeat('x', 100) FROM generate_series(1, 100000) AS i;
VACUUM ANALYZE spatial_locality_rows;
-- Páginas tocadas por uma consulta: Shared Hit Blocks (já estavam no cache do
-- banco) + Shared Read Blocks (vieram do disco), lidos do plano em JSON.
CREATE OR REPLACE FUNCTION spatial_locality_pages_touched(query text) RETURNS int AS $$
DECLARE
    plan json;
BEGIN
    EXECUTE 'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) ' || query INTO plan;
    RETURN (plan->0->'Plan'->>'Shared Hit Blocks')::int + (plan->0->'Plan'->>'Shared Read Blocks')::int;
END;
$$ LANGUAGE plpgsql;

-- @A [valor 8192]  o tamanho da página, em bytes
SHOW block_size;

-- @A [valor 58]  quantas linhas deste exemplo cabem numa página (ctid = página, posição)
SELECT count(*) FROM spatial_locality_rows WHERE ctid >= '(0,0)' AND ctid < '(1,0)';

-- @A [valor 2]  100 ids seguidos: as linhas moram em 2 páginas da tabela
SELECT count(DISTINCT (ctid::text::point)[0]) FROM spatial_locality_rows WHERE id BETWEEN 50001 AND 50100;

-- @A [valor 100]  100 ids espalhados (um a cada 1000): 100 páginas diferentes
SELECT count(DISTINCT (ctid::text::point)[0]) FROM spatial_locality_rows WHERE id % 1000 = 0;

-- @A  aquece a sessão: a primeira consulta ainda carrega catálogo e a metapágina do índice
SELECT count(*) FROM spatial_locality_rows WHERE id BETWEEN 1 AND 10;

-- @A  o plano dos vizinhos: 4 páginas no total (2 do índice + 2 da tabela)
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT sum(length(payload)) FROM spatial_locality_rows WHERE id BETWEEN 50001 AND 50100;

-- @A [valor 4]
SELECT spatial_locality_pages_touched(
    'SELECT sum(length(payload)) FROM spatial_locality_rows WHERE id BETWEEN 50001 AND 50100');

-- @A  o plano dos espalhados: cada id desce o índice de novo e cai numa página diferente
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT sum(length(payload)) FROM spatial_locality_rows
WHERE id = ANY (ARRAY(SELECT generate_series(1000, 100000, 1000)));

-- @A [valor >=300]  as mesmas 100 linhas, 75 vezes mais páginas
SELECT spatial_locality_pages_touched(
    'SELECT sum(length(payload)) FROM spatial_locality_rows
     WHERE id = ANY (ARRAY(SELECT generate_series(1000, 100000, 1000)))');
