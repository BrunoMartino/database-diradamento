-- EXPLAIN · PostgreSQL · 04: chave primária int estoura em 2.147.483.647
--
-- int tem 4 bytes: o maior valor é 2.147.483.647. Numa tabela que cresce
-- sem parar (notificações, eventos, logs), a chave chega lá e todo INSERT
-- passa a falhar. bigint custa 4 bytes a mais por linha (o width mostra) e
-- vai até 9.223.372.036.854.775.807.
--
-- Rodar: tools/run src/performance/explain/postgresql/04_int_overflow.sql

-- @setup  serial é int com uma sequence também int; a sequence começa a um passo do fim
DROP TABLE IF EXISTS notifications;
CREATE TABLE notifications (id serial PRIMARY KEY, message text NOT NULL);
SELECT setval('notifications_id_seq', 2147483646);

-- @A [valor 2147483647]  o último id que cabe
INSERT INTO notifications (message) VALUES ('última que cabe') RETURNING id;

-- @A [erro 2200H]  a sequence chegou ao máximo: daqui em diante todo INSERT falha
INSERT INTO notifications (message) VALUES ('não entra') RETURNING id;

-- @A [erro 22003]  e a coluna int também não aceita o valor seguinte
INSERT INTO notifications (id, message) VALUES (2147483648, 'não entra');

-- @A [erro 2200H]  trocar só a coluna para bigint não basta: a sequence continua int
ALTER TABLE notifications ALTER COLUMN id TYPE bigint;
INSERT INTO notifications (message) VALUES ('ainda não entra') RETURNING id;

-- @A [valor 2147483648]  com a sequence também em bigint, o INSERT volta a passar
ALTER SEQUENCE notifications_id_seq AS bigint;
INSERT INTO notifications (message) VALUES ('agora entra') RETURNING id;

-- O preço de nascer com bigint: 4 bytes a mais no width de cada linha.
-- @setup
DROP TABLE IF EXISTS notifications_int;
DROP TABLE IF EXISTS notifications_bigint;
CREATE TABLE notifications_int    (id int    PRIMARY KEY);
CREATE TABLE notifications_bigint (id bigint PRIMARY KEY);

-- @A [valor 4]
SELECT perf_plan('SELECT id FROM notifications_int') -> 'Plan' ->> 'Plan Width';

-- @A [valor 8]
SELECT perf_plan('SELECT id FROM notifications_bigint') -> 'Plan' ->> 'Plan Width';

-- @setup
DROP TABLE notifications, notifications_int, notifications_bigint;
