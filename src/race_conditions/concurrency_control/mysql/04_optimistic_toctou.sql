-- Controle de concorrência · MySQL · 04: otimista conferido na aplicação (TOCTOU)
--
-- A variante "ler de novo antes de gravar e comparar" não fecha a corrida:
-- entre a conferência e a escrita ainda existe uma janela (time of check
-- to time of use). As duas conferem, as duas veem a versão 7, as duas gravam.
--
-- Rodar: tools/run src/race_conditions/concurrency_control/mysql/04_optimistic_toctou.sql

-- @setup
DROP TABLE IF EXISTS seats;
CREATE TABLE seats (
    id        INT PRIMARY KEY,
    status    VARCHAR(20) NOT NULL DEFAULT 'free',
    booked_by VARCHAR(50),
    version   INT NOT NULL DEFAULT 1
) ENGINE = InnoDB;
INSERT INTO seats (id, version) VALUES (42, 7);

-- @A [valor 7]  A lê e trabalha
SELECT version FROM seats WHERE id = 42;

-- @B [valor 7]  B lê e trabalha
SELECT version FROM seats WHERE id = 42;

-- @A [valor 7]  A confere de novo antes de gravar: continua 7, pode seguir
SELECT version FROM seats WHERE id = 42;

-- @B [valor 7]  B confere de novo: também 7, também pode seguir
SELECT version FROM seats WHERE id = 42;

-- @A [linhas 1]  A grava sem a versão no WHERE
UPDATE seats SET status = 'booked', booked_by = 'ana', version = 8 WHERE id = 42;

-- @B [linhas 1]  B grava por cima: a conferência dele já estava vencida
UPDATE seats SET status = 'booked', booked_by = 'bia', version = 8 WHERE id = 42;

-- @check [valor bia]  lost update, mesmo com a segunda leitura
SELECT booked_by FROM seats WHERE id = 42;
