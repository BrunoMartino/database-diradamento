-- Índices parciais · MySQL · 01: o MySQL não tem índice parcial
--
-- CREATE INDEX ... WHERE não existe no MySQL 8.4: o comando nem chega a ser
-- analisado, para no WHERE com erro de sintaxe (1064). O mesmo vale para
-- ALTER TABLE ... ADD INDEX. O que existe no lugar está em 02_alternatives.
-- Uma sessão só, em formato de cenário porque o erro é a lição.
--
-- Rodar: tools/run src/indexing/partial_indexes/mysql/01_no_partial_index.sql

-- @setup
DROP TABLE IF EXISTS pi_demo;
CREATE TABLE pi_demo (
    id     INT         PRIMARY KEY,
    status VARCHAR(20) NOT NULL
) ENGINE = InnoDB;

-- @A [erro 1064]  a sintaxe do PostgreSQL: erro de sintaxe perto de "WHERE status = 'active'"
CREATE INDEX pi_demo_active ON pi_demo (status) WHERE status = 'active';

-- @A [erro 1064]  pelo ALTER TABLE também não
ALTER TABLE pi_demo ADD INDEX pi_demo_active (status) WHERE status = 'active';

-- @A [valor 0]  nenhum índice foi criado
SELECT COUNT(*) FROM information_schema.statistics
WHERE table_schema = DATABASE() AND table_name = 'pi_demo' AND index_name = 'pi_demo_active';

-- @setup
DROP TABLE pi_demo;
