-- Controle de concorrência · MySQL · 03: lock otimista
--
-- Ninguém trava nada. As duas leem a versão 7 e trabalham em paralelo; a
-- escrita só passa se a versão ainda for a que foi lida. Conferir e gravar
-- acontecem no mesmo UPDATE, então não sobra janela entre os dois.
--
-- Rodar: tools/run src/race_conditions/concurrency_control/mysql/03_optimistic_lock.sql

-- @setup
DROP TABLE IF EXISTS seats;
CREATE TABLE seats (
    id        INT PRIMARY KEY,
    status    VARCHAR(20) NOT NULL DEFAULT 'free',
    booked_by VARCHAR(50),
    version   INT NOT NULL DEFAULT 1
) ENGINE = InnoDB;
INSERT INTO seats (id, version) VALUES (42, 7);

-- @A [valor 7]  A lê o assento e guarda a versão
SELECT version, status FROM seats WHERE id = 42;

-- @B [valor 7]  B lê a mesma versão; ninguém espera ninguém
SELECT version, status FROM seats WHERE id = 42;

-- @A [linhas 1]  A grava: a versão ainda é 7, a reserva entra e a versão vira 8
UPDATE seats SET status = 'booked', booked_by = 'ana', version = version + 1
WHERE id = 42 AND version = 7;

-- @B [linhas 0]  B tenta com a versão 7: 0 linhas afetadas = alguém mudou antes
UPDATE seats SET status = 'booked', booked_by = 'bia', version = version + 1
WHERE id = 42 AND version = 7;

-- @B [valor 8]  conflito: B relê e decide de novo (aqui, assento ocupado: 409)
SELECT version, status, booked_by FROM seats WHERE id = 42;

-- 20 clientes que leram a versão 7 tentando gravar ao mesmo tempo.
-- @setup
UPDATE seats SET status = 'free', booked_by = NULL, version = 7 WHERE id = 42;

-- @paralelo 20 [ok 20, afetadas 1]  nenhum erro, e só uma escrita entra
UPDATE seats SET status = 'booked', booked_by = 'cliente', version = version + 1
WHERE id = 42 AND version = 7;
