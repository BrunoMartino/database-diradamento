-- Performance · PostgreSQL · funções de conferência dos exemplos
--
-- Arquivo de apoio: não roda sozinho, é incluído pelo 00_setup.sql (e pelos
-- exemplos que rodam no PostgreSQL 18, onde a tabela grades não existe).

-- perf_check: falha o arquivo quando a condição não é verdadeira.
CREATE OR REPLACE FUNCTION perf_check(ok boolean, message text) RETURNS text
LANGUAGE plpgsql AS $$
BEGIN
    IF ok IS NOT TRUE THEN
        RAISE EXCEPTION 'não confere: %', message;
    END IF;
    RETURN '✔ ' || message;
END $$;

-- perf_plan: roda EXPLAIN (FORMAT JSON) e devolve o plano, para conferir um
-- campo por código. O segundo argumento são opções a mais: 'ANALYZE, BUFFERS'.
CREATE OR REPLACE FUNCTION perf_plan(query text, options text DEFAULT '') RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE
    plan jsonb;
BEGIN
    EXECUTE format('EXPLAIN (FORMAT JSON%s) %s',
                   CASE WHEN options = '' THEN '' ELSE ', ' || options END, query) INTO plan;
    RETURN plan -> 0;
END $$;
