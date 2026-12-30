-- Controle de concorrência · MySQL · 05: SERIALIZABLE não é otimista no InnoDB
--
-- No PostgreSQL o SERIALIZABLE detecta o conflito no fim e aborta um lado
-- (ver postgresql/05). No InnoDB ele transforma todo SELECT comum em
-- SELECT ... FOR SHARE: as duas leituras passam, mas cada escrita espera o
-- lock compartilhado da outra. O resultado é um deadlock, que o InnoDB
-- resolve abortando uma das transações com o erro 1213.
--
-- Rodar: tools/run src/race_conditions/concurrency_control/mysql/05_serializable_is_locking.sql

-- @setup
DROP TABLE IF EXISTS seats;
CREATE TABLE seats (
    id        INT PRIMARY KEY,
    status    VARCHAR(20) NOT NULL DEFAULT 'free',
    booked_by VARCHAR(50),
    version   INT NOT NULL DEFAULT 1
) ENGINE = InnoDB;
INSERT INTO seats (id) VALUES (42);

-- @A [valor free]  a leitura de A deixa um lock compartilhado na linha
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
START TRANSACTION;
SELECT status FROM seats WHERE id = 42;

-- @B [valor free]  lock compartilhado convive com lock compartilhado: B também lê
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
START TRANSACTION;
SELECT status FROM seats WHERE id = 42;

-- @A [bloqueia, depois linhas 1]  para gravar, A precisa que B solte o lock compartilhado
UPDATE seats SET status = 'booked', booked_by = 'ana' WHERE id = 42;

-- @B [erro 1213]  B pede o mesmo: ciclo de espera, o InnoDB aborta B
UPDATE seats SET status = 'booked', booked_by = 'bia' WHERE id = 42;

-- @A  com B fora, o UPDATE de A acorda
COMMIT;

-- @B [valor booked]  a transação de B foi desfeita inteira: repetir do início
SELECT status FROM seats WHERE id = 42;

-- @check [valor ana]
SELECT booked_by FROM seats WHERE id = 42;
