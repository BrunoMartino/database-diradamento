-- Advisory locks · MySQL · 04: mais de uma chave, ordem consistente
--
-- O MySQL detecta deadlock entre locks nomeados na hora: quem fecha o
-- ciclo recebe o erro 3058 (ER_USER_LOCK_DEADLOCK), que é outro código,
-- diferente do 1213 dos locks de linha, e continua com os locks que já
-- tinha. Travar sempre na mesma ordem (aqui, ordem alfabética do nome)
-- transforma o ciclo em fila.
--
-- Rodar: tools/run src/race_conditions/advisory_locks/mysql/04_lock_ordering.sql

-- Ordens opostas.
-- @A [valor 1]
SELECT GET_LOCK('account:1', 10);

-- @B [valor 1]
SELECT GET_LOCK('account:2', 10);

-- @A [bloqueia, depois valor 1]  A quer a chave 2, que está com B
SELECT GET_LOCK('account:2', 10);

-- @B [erro 3058]  B quer a chave 1, que está com A: ciclo, erro na hora para B
SELECT GET_LOCK('account:1', 10);

-- @B [valor 1]  o erro não soltou nada: B ainda tem a chave 2 e precisa soltá-la para A andar
SELECT RELEASE_ALL_LOCKS();

-- @A [valor 2]
SELECT RELEASE_ALL_LOCKS();

-- A mesma dupla de chaves, sempre em ordem.
-- @A [valor 1]
SELECT GET_LOCK('account:1', 10);

-- @B [bloqueia, depois valor 1]  B também começa pela chave 1: espera ali, sem segurar nada
SELECT GET_LOCK('account:1', 10);

-- @A [valor 1]  A pega a chave 2 sem disputa e termina
SELECT GET_LOCK('account:2', 10);

-- @A [valor 2]
SELECT RELEASE_ALL_LOCKS();

-- @B [valor 1]  B acorda com a chave 1 e pega a 2
SELECT GET_LOCK('account:2', 10);

-- @B [valor 2]
SELECT RELEASE_ALL_LOCKS();

-- O nome do lock tem limite de 64 caracteres.
-- @A [erro 4163]
SELECT GET_LOCK(REPEAT('x', 65), 0);
