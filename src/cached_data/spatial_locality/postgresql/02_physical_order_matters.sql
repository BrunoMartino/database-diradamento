-- Localidade espacial · PostgreSQL · 02: vizinho é quem está na mesma página, não quem tem o id seguinte
--
-- O brinde da página só existe quando as linhas pedidas juntas estão gravadas
-- juntas. A tabela do PostgreSQL (heap) guarda as linhas na ordem em que
-- chegaram, não na ordem da chave. Aqui os mesmos 100000 ids entram em ordem
-- embaralhada: os 100 ids seguidos do exemplo 01 passam a ocupar quase 100
-- páginas. CLUSTER regrava a tabela na ordem do índice e devolve as 2 páginas,
-- mas trava a tabela enquanto roda (até para leitura) e é uma operação única:
-- as linhas gravadas depois voltam a entrar onde houver espaço.
--
-- Rodar: tools/run src/cached_data/spatial_locality/postgresql/02_physical_order_matters.sql

-- @setup
DROP TABLE IF EXISTS spatial_locality_shuffled;
CREATE TABLE spatial_locality_shuffled (id int PRIMARY KEY, payload text NOT NULL);
-- md5 embaralha a ordem de chegada de forma repetível
INSERT INTO spatial_locality_shuffled
SELECT i, repeat('x', 100) FROM generate_series(1, 100000) AS i ORDER BY md5(i::text);
VACUUM ANALYZE spatial_locality_shuffled;
CREATE OR REPLACE FUNCTION spatial_locality_pages_touched(query text) RETURNS int AS $$
DECLARE
    plan json;
BEGIN
    EXECUTE 'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) ' || query INTO plan;
    RETURN (plan->0->'Plan'->>'Shared Hit Blocks')::int + (plan->0->'Plan'->>'Shared Read Blocks')::int;
END;
$$ LANGUAGE plpgsql;

-- @A [valor <0.05]  correlação entre a ordem do id e a ordem física: perto de 0 (no exemplo 01 é 1)
SELECT abs(correlation) FROM pg_stats WHERE tablename = 'spatial_locality_shuffled' AND attname = 'id';

-- @A [valor >=90]  os mesmos 100 ids seguidos, agora espalhados por quase 100 páginas
SELECT count(DISTINCT (ctid::text::point)[0]) FROM spatial_locality_shuffled WHERE id BETWEEN 50001 AND 50100;

-- @A  aquece a sessão
SELECT count(*) FROM spatial_locality_shuffled WHERE id BETWEEN 1 AND 10;

-- @A  o plano: mesma consulta do exemplo 01, que lá tocava 4 páginas
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF, TIMING OFF, SUMMARY OFF)
SELECT sum(length(payload)) FROM spatial_locality_shuffled WHERE id BETWEEN 50001 AND 50100;

-- @A [valor >=90]
SELECT spatial_locality_pages_touched(
    'SELECT sum(length(payload)) FROM spatial_locality_shuffled WHERE id BETWEEN 50001 AND 50100');

-- @A  CLUSTER regrava a tabela inteira na ordem do índice
BEGIN;
CLUSTER spatial_locality_shuffled USING spatial_locality_shuffled_pkey;

-- @B [bloqueia, depois valor 2]  até um SELECT espera o CLUSTER terminar; depois, os 100 ids cabem em 2 páginas
SELECT count(DISTINCT (ctid::text::point)[0]) FROM spatial_locality_shuffled WHERE id BETWEEN 50001 AND 50100;

-- @A
COMMIT;

-- @A [valor >=0.99]  a correlação voltou a 1
ANALYZE spatial_locality_shuffled;
SELECT correlation FROM pg_stats WHERE tablename = 'spatial_locality_shuffled' AND attname = 'id';

-- @A [valor 4]
SELECT spatial_locality_pages_touched(
    'SELECT sum(length(payload)) FROM spatial_locality_shuffled WHERE id BETWEEN 50001 AND 50100');

-- @A [valor 1]  uma linha nova não respeita a ordem: o id 50050 regravado vai para a última página
DELETE FROM spatial_locality_shuffled WHERE id = 50050;
INSERT INTO spatial_locality_shuffled VALUES (50050, repeat('x', 100));
SELECT count(*) FROM spatial_locality_shuffled
WHERE id = 50050 AND (ctid::text::point)[0] = (SELECT max((ctid::text::point)[0]) FROM spatial_locality_shuffled);
