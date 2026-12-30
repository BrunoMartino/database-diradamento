-- Advisory locks · MySQL · 03: a armadilha do lock de sessão
--
-- GET_LOCK é sempre de sessão. Ele sobrevive a COMMIT, a ROLLBACK e a
-- erro: só sai com RELEASE_LOCK, chamado uma vez para cada vez que foi
-- pego, com RELEASE_ALL_LOCKS ou quando a conexão fecha. Com pool de
-- conexões, um caminho de erro que pula o RELEASE_LOCK devolve a conexão
-- ao pool ainda com o lock.
--
-- Rodar: tools/run src/race_conditions/advisory_locks/mysql/03_session_lock_trap.sql

-- @setup
DROP TABLE IF EXISTS lock_holders;
CREATE TABLE lock_holders (connection_id BIGINT NOT NULL) ENGINE = InnoDB;

-- Requisição 1, na conexão A: pega o lock, o trabalho dá erro, o RELEASE_LOCK (que vinha depois) nunca roda.
-- @A [valor 1]
SELECT GET_LOCK('report:2027-01-10', 10);

-- @A [erro 1146]
START TRANSACTION;
SELECT * FROM table_that_does_not_exist;

-- @A  a aplicação trata o erro, desfaz a transação e devolve a conexão ao pool
ROLLBACK;

-- @check [valor Sleep]  a conexão A está ociosa e continua dona do lock
SELECT p.command FROM performance_schema.processlist AS p WHERE p.id = IS_USED_LOCK('report:2027-01-10');

-- @B [valor 0]  outra conexão não consegue a chave
SELECT GET_LOCK('report:2027-01-10', 0);

-- @B [valor 0]  nem consegue soltar o lock dos outros: RELEASE_LOCK devolve 0
SELECT RELEASE_LOCK('report:2027-01-10');

-- @B [valor NULL]  e devolve NULL para um lock que não existe
SELECT RELEASE_LOCK('no-such-lock');

-- @B [bloqueia, depois valor 1]  esperando com prazo de 20 s
SELECT GET_LOCK('report:2027-01-10', 20);

-- Requisição 2 reaproveita a conexão A: pega o lock de novo (é reentrante) e solta uma vez, como manda o código.
-- @A [valor 1]
SELECT GET_LOCK('report:2027-01-10', 10);

-- @A [valor 1]
SELECT RELEASE_LOCK('report:2027-01-10');

-- @check [valor 1]  B continua esperando: o lock foi pego duas vezes e solto uma
SELECT count(*) FROM performance_schema.metadata_locks WHERE object_type = 'USER LEVEL LOCK' AND lock_status = 'PENDING';

-- @A [valor 1]  só o segundo RELEASE_LOCK zera a contagem e acorda B
SELECT RELEASE_LOCK('report:2027-01-10');

-- @B [valor 1]
SELECT RELEASE_LOCK('report:2027-01-10');

-- As saídas de emergência: RELEASE_ALL_LOCKS() e o fim da conexão.
-- @A [valor 2]  devolve quantos locks soltou
SELECT GET_LOCK('k1', 0);
SELECT GET_LOCK('k2', 0);
SELECT RELEASE_ALL_LOCKS();

-- @A [linhas 1]
SELECT GET_LOCK('k3', 0);
INSERT INTO lock_holders VALUES (CONNECTION_ID());

-- @B [bloqueia, depois valor 1]
SELECT GET_LOCK('k3', 20);

-- @C  a conexão A é derrubada: o lock dela vai junto e B acorda
SET @holder = (SELECT connection_id FROM lock_holders);
KILL @holder;

-- @B [valor 1]
SELECT RELEASE_LOCK('k3');
