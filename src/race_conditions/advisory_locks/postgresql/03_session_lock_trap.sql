-- Advisory locks · PostgreSQL · 03: a armadilha do lock de sessão
--
-- pg_advisory_lock (sem "xact") pertence à conexão, não à transação. Ele
-- sobrevive a COMMIT, a ROLLBACK e a erro: só sai com pg_advisory_unlock,
-- chamado uma vez para cada vez que foi pego, ou quando a conexão fecha.
-- Com pool de conexões, um caminho de erro que pula o unlock devolve a
-- conexão ao pool ainda com o lock, e todo o resto fica esperando uma
-- conexão ociosa.
--
-- Rodar: tools/run src/race_conditions/advisory_locks/postgresql/03_session_lock_trap.sql

-- Requisição 1, na conexão A: pega o lock, o trabalho dá erro, o unlock (que vinha depois) nunca roda.
-- @A [linhas 1]
SELECT pg_advisory_lock(hashtext('report:2027-01-10'));

-- @A [erro 22012]
BEGIN;
SELECT 1 / 0;

-- @A  a aplicação trata o erro, desfaz a transação e devolve a conexão ao pool
ROLLBACK;

-- @check [valor idle]  a conexão A está ociosa, sem transação, e continua dona do lock
SELECT a.state FROM pg_locks AS l JOIN pg_stat_activity AS a USING (pid) WHERE l.locktype = 'advisory' AND l.granted;

-- @B [valor False]  outra conexão não consegue a chave
SELECT pg_try_advisory_lock(hashtext('report:2027-01-10'));

-- @B [bloqueia, depois linhas 1]  e, na versão que espera, fica parada sem prazo
SELECT pg_advisory_lock(hashtext('report:2027-01-10'));

-- Requisição 2 reaproveita a conexão A: pega o lock de novo (é reentrante) e solta uma vez, como manda o código.
-- @A [linhas 1]
SELECT pg_advisory_lock(hashtext('report:2027-01-10'));

-- @A  o trabalho da requisição 2, numa transação que termina bem: o COMMIT também não solta nada
BEGIN;
SELECT 1;
COMMIT;

-- @A [valor True]
SELECT pg_advisory_unlock(hashtext('report:2027-01-10'));

-- @check [valor 1]  B continua esperando: o lock foi pego duas vezes e solto uma
SELECT count(*) FROM pg_locks WHERE locktype = 'advisory' AND NOT granted;

-- @A [valor True]  só o segundo unlock zera a contagem e acorda B
SELECT pg_advisory_unlock(hashtext('report:2027-01-10'));

-- @A [valor False]  um unlock a mais não dá erro: devolve false e um WARNING
SELECT pg_advisory_unlock(hashtext('report:2027-01-10'));

-- @B [valor True]
SELECT pg_advisory_unlock(hashtext('report:2027-01-10'));

-- As saídas de emergência: pg_advisory_unlock_all(), DISCARD ALL (o reset que um pool pode rodar ao receber a conexão de volta) e o fim da conexão.
-- @A [linhas 1]
SELECT pg_advisory_lock(1);
SELECT pg_advisory_lock(2);

-- @A
DISCARD ALL;

-- @check [valor 0]  DISCARD ALL soltou os dois
SELECT count(*) FROM pg_locks WHERE locktype = 'advisory';

-- @A [linhas 1]
SELECT pg_advisory_lock(3);

-- @B [bloqueia, depois linhas 1]
SELECT pg_advisory_lock(3);

-- @C [valor True]  a conexão A é derrubada: o lock dela vai junto e B acorda
SELECT pg_terminate_backend(pid) FROM pg_locks WHERE locktype = 'advisory' AND granted;

-- @B [valor True]
SELECT pg_advisory_unlock(3);
