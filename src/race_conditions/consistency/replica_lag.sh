#!/usr/bin/env bash
# Consistência · réplica: o que um seguidor enxerga logo depois do COMMIT no líder (PostgreSQL)
#
# Com um banco só, o dado commitado aparece na leitura seguinte (exemplos
# 02_read_your_writes). Com líder e seguidor, a leitura feita no seguidor
# pode vir atrasada. Este roteiro sobe um líder e um seguidor do
# PostgreSQL 16 por streaming replication e mede três coisas:
#
#   1. replicação assíncrona (o padrão): grava no líder e lê no seguidor
#      imediatamente, 500 vezes; conta quantas leituras vieram sem o dado;
#   2. o mecanismo: com a aplicação do WAL pausada no seguidor, o dado
#      commitado no líder não existe no seguidor até a pausa acabar;
#   3. replicação síncrona com synchronous_commit = remote_apply: nenhuma
#      leitura atrasada, e o preço: o COMMIT do líder só volta depois que o
#      seguidor aplicou. Com o seguidor parado por 2 s, o COMMIT leva 2 s.
#
# Não usa o docker-compose do repositório: cria dois containers e uma rede
# próprios e remove tudo no fim (também em caso de erro).
#
# Rodar: src/race_conditions/consistency/replica_lag.sh
#        REPLICA_LAB_PREFIX=outro_nome src/race_conditions/consistency/replica_lag.sh
set -euo pipefail

PREFIX="${REPLICA_LAB_PREFIX:-replica_lab}"
NETWORK="${PREFIX}_net"
LEADER="${PREFIX}_leader"
FOLLOWER="${PREFIX}_follower"
IMAGE="postgres:16-alpine"

cleanup() {
  docker rm -f "$LEADER" "$FOLLOWER" >/dev/null 2>&1 || true
  docker network rm "$NETWORK" >/dev/null 2>&1 || true
}
trap cleanup EXIT
cleanup

leader() { docker exec -i "$LEADER" psql -X -q -U lab -d lab -v ON_ERROR_STOP=1 "$@"; }
follower() { docker exec -i "$FOLLOWER" psql -X -q -U lab -d lab -v ON_ERROR_STOP=1 "$@"; }
wait_ready() {
  for _ in $(seq 1 60); do
    if docker exec "$1" psql -X -q -U lab -d lab -Atc 'SELECT 1' >/dev/null 2>&1; then return 0; fi
    sleep 1
  done
  echo "o container $1 não ficou pronto" >&2
  exit 1
}

echo "== subindo o líder e o seguidor =="
docker network create "$NETWORK" >/dev/null
docker run -d --name "$LEADER" --network "$NETWORK" \
  -e POSTGRES_USER=lab -e POSTGRES_PASSWORD=lab -e POSTGRES_DB=lab \
  -e POSTGRES_HOST_AUTH_METHOD=trust "$IMAGE" >/dev/null
wait_ready "$LEADER"
sleep 2  # a imagem reinicia o servidor uma vez ao terminar a inicialização
wait_ready "$LEADER"
# libera conexões de replicação dentro da rede do laboratório
docker exec "$LEADER" sh -c 'echo "host replication all all trust" >> "$PGDATA/pg_hba.conf"'
leader -Atc 'SELECT pg_reload_conf()' >/dev/null

# o seguidor nasce de uma cópia do líder (pg_basebackup -R já deixa o standby configurado)
docker run -d --name "$FOLLOWER" --network "$NETWORK" --user postgres "$IMAGE" sh -c \
  "pg_basebackup -h $LEADER -U lab -D \"\$PGDATA\" -R -X stream && chmod 700 \"\$PGDATA\" && exec postgres" >/dev/null
wait_ready "$FOLLOWER"

leader <<SQL
CREATE EXTENSION IF NOT EXISTS dblink;
CREATE TABLE replica_probe (id int PRIMARY KEY, note text NOT NULL);
-- Grava no líder, commita e lê a mesma linha no seguidor, por uma conexão já aberta.
CREATE PROCEDURE probe_follower(p_first int, p_rounds int, INOUT stale int) AS \$\$
DECLARE
    v_id   int;
    v_seen int;
BEGIN
    stale := 0;
    PERFORM dblink_connect('follower', 'host=$FOLLOWER dbname=lab user=lab');
    COMMIT;
    FOR v_id IN p_first .. p_first + p_rounds - 1 LOOP
        INSERT INTO replica_probe (id, note) VALUES (v_id, 'probe');
        COMMIT;
        SELECT seen INTO v_seen
        FROM dblink('follower', format('SELECT count(*) FROM replica_probe WHERE id = %s', v_id)) AS answer (seen int);
        IF v_seen = 0 THEN
            stale := stale + 1;
        END IF;
    END LOOP;
    PERFORM dblink_disconnect('follower');
END;
\$\$ LANGUAGE plpgsql;
SQL
sleep 1

echo
echo "== quem está replicando (visto do líder) =="
leader -c "SELECT application_name, state, sync_state FROM pg_stat_replication"
echo "seguidor em modo somente leitura (pg_is_in_recovery): $(follower -Atc 'SELECT pg_is_in_recovery()')"

echo
echo "== 1. replicação assíncrona: 500 gravações no líder, cada uma lida em seguida no seguidor =="
for run in 1 2 3; do
  stale=$(leader -Atc "CALL probe_follower($((run * 1000)), 500, 0)")
  echo "execução $run: $stale de 500 leituras no seguidor vieram SEM o dado já commitado no líder"
done
sleep 1
echo "um instante depois, linhas no líder: $(leader -Atc 'SELECT count(*) FROM replica_probe'); no seguidor: $(follower -Atc 'SELECT count(*) FROM replica_probe')"

echo
echo "== 2. o mecanismo: o seguidor só enxerga o que já aplicou =="
follower -Atc "SELECT pg_wal_replay_pause()" >/dev/null
leader -Atc "INSERT INTO replica_probe (id, note) VALUES (1, 'commitado no líder')"
sleep 1
echo "aplicação do WAL pausada no seguidor; linha id=1 commitada no líder"
echo "  leitura no líder:    $(leader -Atc 'SELECT count(*) FROM replica_probe WHERE id = 1') linha"
echo "  leitura no seguidor: $(follower -Atc 'SELECT count(*) FROM replica_probe WHERE id = 1') linha"
follower -Atc "SELECT pg_wal_replay_resume()" >/dev/null
sleep 1
echo "aplicação retomada"
echo "  leitura no seguidor: $(follower -Atc 'SELECT count(*) FROM replica_probe WHERE id = 1') linha"

echo
echo "== 3. replicação síncrona com remote_apply =="
leader -Atc "ALTER SYSTEM SET synchronous_standby_names = '*'" >/dev/null
leader -Atc "SELECT pg_reload_conf()" >/dev/null
sleep 1
leader -c "SELECT application_name, state, sync_state FROM pg_stat_replication"
for run in 1 2 3; do
  stale=$(leader -At -c "SET synchronous_commit = remote_apply" -c "CALL probe_follower($((run * 1000 + 500)), 500, 0)")
  echo "execução $run: $stale de 500 leituras no seguidor vieram SEM o dado já commitado no líder"
done

echo
echo "o preço: seguidor com a aplicação pausada por 2 s; quanto tempo o COMMIT do líder leva?"
follower -Atc "SELECT pg_wal_replay_pause()" >/dev/null
(sleep 2; follower -Atc "SELECT pg_wal_replay_resume()" >/dev/null) &
leader -At <<'SQL'
SET synchronous_commit = remote_apply;
SELECT clock_timestamp() AS started \gset
INSERT INTO replica_probe (id, note) VALUES (2, 'espera o seguidor aplicar');
SELECT 'COMMIT com remote_apply: ' || round(extract(epoch FROM clock_timestamp() - :'started'::timestamptz)::numeric, 1) || ' s';
SET synchronous_commit = local;
SELECT clock_timestamp() AS started \gset
INSERT INTO replica_probe (id, note) VALUES (3, 'não espera o seguidor');
SELECT 'COMMIT com synchronous_commit = local: ' || round(extract(epoch FROM clock_timestamp() - :'started'::timestamptz)::numeric, 1) || ' s';
SQL
wait

echo
echo "== fim: removendo os containers e a rede =="
