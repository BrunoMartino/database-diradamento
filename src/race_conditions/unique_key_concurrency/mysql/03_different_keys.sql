-- Chave única e concorrência · MySQL · 03: chaves diferentes não esperam
--
-- A disputa é pela chave, não pela tabela. Com as duas transações abertas,
-- A insere o id 4 e B insere o id 3: nenhuma espera a outra e as duas
-- commitam. Com 20 conexões inserindo ids diferentes ao mesmo tempo, as 20
-- passam.
--
-- Rodar: tools/run src/race_conditions/unique_key_concurrency/mysql/03_different_keys.sql

-- @setup
DROP TABLE IF EXISTS tickets;
CREATE TABLE tickets (
    id    INT PRIMARY KEY,
    owner VARCHAR(50) NOT NULL
) ENGINE = InnoDB;
INSERT INTO tickets (id, owner) VALUES (1, 'ana'), (2, 'bia');

-- @A [linhas 1]  A insere o id 4 e não commita
START TRANSACTION;
INSERT INTO tickets (id, owner) VALUES (4, 'ana');

-- @B [linhas 1]  B insere o id 3 com A ainda aberta: passa na hora, sem esperar
START TRANSACTION;
INSERT INTO tickets (id, owner) VALUES (3, 'bia');

-- @B  B, que começou depois, pode até commitar antes
COMMIT;

-- @A
COMMIT;

-- @check [valor 4]  as quatro linhas estão lá
SELECT count(*) FROM tickets;

-- 20 conexões, cada uma com um id diferente (CONNECTION_ID() é único por conexão).
-- @paralelo 20 [ok 20, afetadas 20]  nenhuma espera, nenhum erro
INSERT INTO tickets (id, owner) VALUES (1000000 + CONNECTION_ID(), 'cliente');

-- @check [valor 24]
SELECT count(*) FROM tickets;
