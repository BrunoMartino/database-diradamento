-- EXPLAIN · MySQL · 05: chave primária INT estoura em 2.147.483.647
--
-- INT tem 4 bytes: o maior valor com sinal é 2.147.483.647. Quando o
-- AUTO_INCREMENT chega lá, ele para de crescer e o MySQL tenta gravar o
-- mesmo id de novo. O erro que a aplicação recebe não fala em estouro: é
-- "Duplicate entry" na chave primária (1062).
--
-- Rodar: tools/run src/performance/explain/mysql/05_int_overflow.sql

-- @setup  o contador começa a um passo do fim
DROP TABLE IF EXISTS notifications;
CREATE TABLE notifications (
    id      INT NOT NULL AUTO_INCREMENT PRIMARY KEY,
    message VARCHAR(50) NOT NULL
) ENGINE = InnoDB AUTO_INCREMENT = 2147483646;

-- @A [valor 2147483646]
INSERT INTO notifications (message) VALUES ('penúltima');
SELECT LAST_INSERT_ID();

-- @A [valor 2147483647]  o último id que cabe
INSERT INTO notifications (message) VALUES ('última que cabe');
SELECT LAST_INSERT_ID();

-- @A [erro 1062]  o contador não passa do máximo: o INSERT tenta repetir 2147483647
INSERT INTO notifications (message) VALUES ('não entra');

-- @A [erro 1264]  e o valor seguinte, informado à mão, não cabe na coluna
INSERT INTO notifications (id, message) VALUES (2147483648, 'não entra');

-- @A [valor 2147483648]  com BIGINT o INSERT volta a passar (o ALTER reescreve a tabela inteira)
ALTER TABLE notifications MODIFY id BIGINT NOT NULL AUTO_INCREMENT;
INSERT INTO notifications (message) VALUES ('agora entra');
SELECT LAST_INSERT_ID();

-- @setup
DROP TABLE notifications;
