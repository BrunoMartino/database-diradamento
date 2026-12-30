-- Dimensionar o pool · PostgreSQL · 01: o que o servidor diz sobre conexões
--
-- Onde olhar, do lado do servidor, antes de escolher o tamanho de um pool: o
-- limite de conexões, as vagas reservadas ao administrador, quantas conexões
-- estão abertas e em que estado. Uma conexão parada com transação aberta
-- aparece como "idle in transaction": é assim que o servidor enxerga o
-- cliente que o pool emprestou e ninguém devolveu.
--
-- Rodar: tools/run src/connection_pooling/pool_sizing/postgresql/01_server_limits.sql

-- @A [valor 100]  o limite: instâncias × max de cada pool tem de caber aqui, com folga
SHOW max_connections;

-- @A [valor 3]  vagas que só superusuário ocupa, para o administrador entrar com o banco lotado
SHOW superuser_reserved_connections;

-- @A [valor 0]  padrão: o servidor nunca encerra sozinho uma transação esquecida aberta
SHOW idle_in_transaction_session_timeout;

-- @A  a sessão A abre uma transação e para: um cliente do pool que não foi devolvido
BEGIN;
SELECT 1;

-- @B [valor 1]  a sessão B enxerga A parada com a transação aberta
SELECT count(*) FROM pg_stat_activity
 WHERE datname = current_database() AND state = 'idle in transaction';

-- @B  uma linha por conexão: cada uma é um processo do servidor (pid)
SELECT pid, state, date_trunc('second', clock_timestamp() - state_change) AS in_this_state
  FROM pg_stat_activity
 WHERE backend_type = 'client backend'
 ORDER BY pid;

-- @B [valor <=100]  quantas vagas estão em uso agora
SELECT count(*) FROM pg_stat_activity WHERE backend_type = 'client backend';

-- @A
ROLLBACK;
