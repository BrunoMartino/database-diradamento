-- Dimensionar o pool · MySQL · 01: o que o servidor diz sobre conexões
--
-- Onde olhar, do lado do servidor, antes de escolher o tamanho de um pool: o
-- limite de conexões, quantas estão abertas, o pico desde que o servidor
-- subiu e quantas ele já recusou. Uma conexão parada com transação aberta
-- aparece em performance_schema.events_transactions_current: é assim que o
-- servidor enxerga a conexão que o pool emprestou e ninguém devolveu.
--
-- Rodar: tools/run src/connection_pooling/pool_sizing/mysql/01_server_limits.sql

-- @A [valor 151]  o limite: instâncias × tamanho de cada pool tem de caber aqui, com folga
SELECT @@max_connections;

-- @A [valor one-thread-per-connection]  cada conexão ocupa uma thread do servidor
SELECT @@thread_handling;

-- @A [valor 28800]  segundos até o servidor fechar uma conexão ociosa (8 horas)
SELECT @@wait_timeout;

-- @A  a sessão A abre uma transação e para: uma conexão do pool que não foi devolvida
BEGIN;
SELECT 1;

-- @B [valor 1]  a sessão B enxerga A parada com a transação aberta
SELECT COUNT(*)
  FROM performance_schema.events_transactions_current e
  JOIN performance_schema.threads t USING (THREAD_ID)
 WHERE e.STATE = 'ACTIVE' AND t.PROCESSLIST_ID <> CONNECTION_ID();

-- @B  uma linha por conexão; COMMAND = Sleep é conexão ociosa
SELECT ID, USER, COMMAND, TIME, STATE
  FROM performance_schema.processlist
 WHERE COMMAND <> 'Daemon'
 ORDER BY ID;

-- @B [linhas 4]  abertas agora, pico desde a subida, e recusadas por falta de vaga
SHOW GLOBAL STATUS WHERE Variable_name IN
  ('Threads_connected', 'Threads_running', 'Max_used_connections', 'Connection_errors_max_connections');

-- @A
ROLLBACK;
