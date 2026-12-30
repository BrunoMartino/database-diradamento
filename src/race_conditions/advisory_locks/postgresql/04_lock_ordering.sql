-- Advisory locks · PostgreSQL · 04: mais de uma chave, ordem consistente
--
-- Advisory lock entra no mesmo detector de deadlock dos locks de linha.
-- Dois processos que travam as chaves 1 e 2 em ordens opostas formam um
-- ciclo, e um deles é abortado com 40P01. Travar sempre na mesma ordem
-- (aqui, a chave menor primeiro) transforma o ciclo em fila.
--
-- Rodar: tools/run src/race_conditions/advisory_locks/postgresql/04_lock_ordering.sql

-- Ordens opostas.
-- @A [linhas 1]  A adia a própria detecção, para a vítima ser sempre B neste cenário
SET deadlock_timeout = '10s';
BEGIN;
SELECT pg_advisory_xact_lock(1);

-- @B [linhas 1]
BEGIN;
SELECT pg_advisory_xact_lock(2);

-- @A [bloqueia, depois linhas 1]  A quer a chave 2, que está com B
SELECT pg_advisory_xact_lock(2);

-- @B [bloqueia, depois erro 40P01]  B quer a chave 1, que está com A: ciclo. 1 s depois, B é abortada
SELECT pg_advisory_xact_lock(1);

-- @B
ROLLBACK;

-- @A
COMMIT;

-- A mesma dupla de chaves, sempre a menor primeiro.
-- @A [linhas 1]
BEGIN;
SELECT pg_advisory_xact_lock(1);

-- @B [bloqueia, depois linhas 1]  B também começa pela chave 1: espera ali, sem segurar nada
BEGIN;
SELECT pg_advisory_xact_lock(1);

-- @A [linhas 1]  A pega a chave 2 sem disputa e termina
SELECT pg_advisory_xact_lock(2);

-- @A
COMMIT;

-- @B [linhas 1]  B acorda com a chave 1 e pega a 2
SELECT pg_advisory_xact_lock(2);

-- @B
COMMIT;

-- A chave de um argumento (bigint) e a de dois (int, int) são espaços separados.
-- @A [linhas 1]
SELECT pg_advisory_lock(1);

-- @B [valor True]  (0, 1) não é a chave 1: não conflita
SELECT pg_try_advisory_lock(0, 1);

-- @B [valor False]  a chave 1, sim
SELECT pg_try_advisory_lock(1);

-- @A
SELECT pg_advisory_unlock_all();

-- @B
SELECT pg_advisory_unlock_all();
