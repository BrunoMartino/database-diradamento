-- VACUUM · PostgreSQL · 06: transação aberta segura o vacuum (Experimento 3)
--
-- O vacuum só remove o que nenhuma transação aberta ainda pode enxergar.
-- A sessão A abre uma transação REPEATABLE READ e fica parada. Para ela,
-- as versões antigas das linhas que B atualizar depois continuam valendo.
-- O VACUUM de B passa e não leva nada: "dead but not yet removable". Só
-- depois do COMMIT de A a limpeza acontece.
--
-- Pressupõe 00_setup.sql.
-- Rodar: tools/run src/performance/vacuum/postgresql/06_open_transaction_holds_vacuum.sql

-- @setup  só no laboratório: autovacuum desligado na tabela; e a tabela começa sem linhas mortas
ALTER TABLE grades SET (autovacuum_enabled = off);
VACUUM grades;

-- @A [valor 9]  A abre a transação, lê e fica parada
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT count(*) FROM grades WHERE id < 10;

-- @B [linhas 1000000]  B atualiza 1 milhão de linhas
UPDATE grades SET g = g + 1 WHERE id <= 1000000;

-- @B  o VACUUM passa e não leva nada: "1000000 are dead but not yet removable"
VACUUM (VERBOSE) grades;

-- @B [valor >= 1000000]  as linhas mortas continuam lá
SELECT pg_stat_force_next_flush();
SELECT n_dead_tup FROM pg_stat_user_tables WHERE relname = 'grades';

-- @B [linhas 1]  quem está segurando: a sessão com o backend_xmin mais antigo
SELECT pid, state, age(backend_xmin) AS xmin_age, now() - xact_start AS aberta_ha
FROM pg_stat_activity
WHERE backend_xmin IS NOT NULL AND pid <> pg_backend_pid()
ORDER BY age(backend_xmin) DESC;

-- @B [valor idle in transaction]  é a sessão A, parada dentro da transação
SELECT state FROM pg_stat_activity
WHERE backend_xmin IS NOT NULL AND pid <> pg_backend_pid()
ORDER BY age(backend_xmin) DESC LIMIT 1;

-- @A  A termina
COMMIT;

-- @B  agora o VACUUM remove: "tuples: 1000000 removed"
VACUUM (VERBOSE) grades;

-- @B [valor 0]
SELECT pg_stat_force_next_flush();
SELECT n_dead_tup FROM pg_stat_user_tables WHERE relname = 'grades';
