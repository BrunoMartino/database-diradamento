#!/usr/bin/env bash
# Durabilidade · teste de queda: o que sobrevive quando o processo do banco morre
#
# Mata o processo de cada banco com SIGKILL (docker compose kill), sem
# chance de desligar direito, sobe de novo e confere o que ficou.
#
#   Parte 1  PostgreSQL, MySQL e MongoDB, configuração padrão:
#            a transação commitada antes da queda está lá; a que estava
#            aberta, não.
#   Parte 2  Redis, na configuração do docker-compose: as chaves gravadas
#            somem. Só volta o que estava no último snapshot (SAVE). E
#            MULTI/EXEC não desfaz nada quando um comando falha.
#            Memcached: tudo o que foi gravado some.
#   Parte 3  Durabilidade afrouxada: um cliente grava sem parar, anota cada
#            confirmação que recebeu, e o banco é morto no meio. Depois da
#            volta, compara-se a última confirmação recebida com o que
#            está gravado.
#              PostgreSQL  synchronous_commit = on  x  off
#              MySQL       innodb_flush_log_at_trx_commit = 1  x  2  x  0
#              MongoDB     { w: 1, j: true }  x  { w: 1, j: false }
#
# ATENÇÃO: derruba e sobe os containers postgres, mysql, mongodb, redis e
# memcached do projeto compose em uso (o de COMPOSE_PROJECT_NAME, ou o padrão do
# docker-compose.yml). Use só no laboratório deste repositório.
#
# SIGKILL no processo simula a queda do servidor de banco, não a queda de
# energia: o que o processo já entregou ao sistema operacional sobrevive.
# Por isso a parte 3 só enxerga perda nas configurações em que o dado
# confirmado ainda estava na memória do processo.
#
# Rodar: src/race_conditions/durability/crash_test.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"
compose=(docker compose --progress quiet)
work="$(mktemp -d "${TMPDIR:-/tmp}/crash_test.XXXXXX")"
failures=0

pg() { "${compose[@]}" exec -T postgres psql -X -q -U lab -d lab -v ON_ERROR_STOP=1 "$@"; }
my() { "${compose[@]}" exec -T -e MYSQL_PWD=lab mysql mysql -uroot -N -B lab "$@"; }
mongo() { "${compose[@]}" exec -T mongodb mongosh --quiet lab "$@"; }
redis() { "${compose[@]}" exec -T redis redis-cli "$@"; }
memc() {  # fala o protocolo de texto do Memcached pela porta publicada
  exec 3<>"/dev/tcp/127.0.0.1/${MEMCACHED_PORT:-51211}"
  printf '%b' "$1" >&3
  timeout 3 cat <&3 | tr -d '\r'
  exec 3>&-
}

ok() { echo "    ✔ $1"; }
fail() { echo "    ✘ $1"; failures=$((failures + 1)); }
expect() { if [[ "$1" == "$2" ]]; then ok "$3"; else fail "$3 (esperava '$2', veio '$1')"; fi; }

crash() {  # mata o processo do serviço e sobe de novo
  "${compose[@]}" kill -s SIGKILL "$1"
  # a porta publicada pode levar um instante para ser liberada depois do kill: tenta de novo
  for _ in 1 2 3 4 5; do
    if "${compose[@]}" up -d --wait "$1" 2>/dev/null; then return 0; fi
    sleep 2
  done
  echo "o serviço $1 não voltou" >&2
  exit 1
}
last_ack() { grep -oE '[0-9]+' "$1" | tail -1; }

"${compose[@]}" up -d --wait postgres mysql mongodb redis memcached

echo "== Parte 1: commitado sobrevive, não commitado some =="

echo "[postgresql]"
pg -c "SET client_min_messages = warning" -c "DROP TABLE IF EXISTS durable_events" \
   -c "CREATE TABLE durable_events (id int PRIMARY KEY, note text NOT NULL)" \
   -c "INSERT INTO durable_events VALUES (1, 'commitado antes da queda')"
# uma sessão abre transação, grava e fica parada sem commitar
pg -c "BEGIN" -c "INSERT INTO durable_events VALUES (2, 'nunca commitado')" -c "SELECT pg_sleep(600)" >/dev/null 2>&1 &
sleep 2
crash postgres
wait
expect "$(pg -Atc "SELECT string_agg(id::text, ',' ORDER BY id) FROM durable_events")" "1" \
  "depois da queda existe a linha 1 (commitada) e não existe a linha 2 (transação aberta)"
"${compose[@]}" logs postgres 2>&1 | grep -E "was not properly shut down|redo done" | tail -2 | sed 's/^/    log: /'

echo "[mysql]"
my -e "DROP TABLE IF EXISTS durable_events; CREATE TABLE durable_events (id INT PRIMARY KEY, note VARCHAR(50) NOT NULL) ENGINE = InnoDB; INSERT INTO durable_events VALUES (1, 'commitado antes da queda');"
my -e "START TRANSACTION; INSERT INTO durable_events VALUES (2, 'nunca commitado'); DO SLEEP(600);" >/dev/null 2>&1 &
sleep 2
crash mysql
wait
expect "$(my -e "SELECT GROUP_CONCAT(id ORDER BY id) FROM durable_events")" "1" \
  "depois da queda existe a linha 1 (commitada) e não existe a linha 2 (transação aberta)"

echo "[mongodb]"
mongo --eval 'db.durable_events.drop(); db.durable_events.insertOne({ _id: 1, note: "commitado antes da queda" });' >/dev/null
mongo --eval 'const s = db.getMongo().startSession(); s.startTransaction(); s.getDatabase("lab").durable_events.insertOne({ _id: 2, note: "nunca commitado" }); sleep(600000);' >/dev/null 2>&1 &
sleep 3
crash mongodb
wait
expect "$(mongo --eval 'print(db.durable_events.find().sort({ _id: 1 }).toArray().map((d) => d._id).join(","))')" "1" \
  "depois da queda existe o documento 1 (confirmado) e não existe o documento 2 (transação aberta)"

echo
echo "== Parte 2: Redis não é banco durável =="
redis flushall >/dev/null
echo "    configuração: save = '$(redis config get save | tail -1)', appendonly = $(redis config get appendonly | tail -1)"

echo "[redis] MULTI/EXEC com um comando que falha no meio"
redis set stock 10 >/dev/null
redis set label abc >/dev/null
printf 'MULTI\nDECR stock\nINCR label\nDECR stock\nEXEC\n' | redis | sed 's/^/    /'
expect "$(redis get stock)" "8" "o INCR num texto falhou e os dois DECR ficaram: não há rollback"

echo "[redis] chaves gravadas e servidor morto"
redis set session:ana token-1 >/dev/null
redis set cart:ana "3 itens" >/dev/null
expect "$(redis dbsize)" "4" "4 chaves gravadas e confirmadas com OK"
crash redis
expect "$(redis dbsize)" "0" "depois da queda: nenhuma chave"

echo "[redis] só volta o que estava no último snapshot"
redis set session:ana token-1 >/dev/null
redis save >/dev/null
redis set cart:ana "3 itens" >/dev/null
crash redis
expect "$(redis exists session:ana)" "1" "a chave gravada antes do SAVE voltou"
expect "$(redis exists cart:ana)" "0" "a chave gravada depois do SAVE se perdeu"
redis flushall >/dev/null

echo "[memcached] chave gravada e servidor morto"
expect "$(memc 'set session:ana 0 0 7\r\ntoken-1\r\nquit\r\n')" "STORED" "chave gravada e confirmada com STORED"
expect "$(memc 'get session:ana\r\nquit\r\n' | head -2 | tail -1)" "token-1" "a chave está lá"
crash memcached
sleep 1
expect "$(memc 'get session:ana\r\nquit\r\n')" "END" "depois da queda: a leitura não devolve nada"

echo
echo "== Parte 3: durabilidade afrouxada =="
echo "    (as contagens variam a cada execução; a carga da máquina muda quantas escritas cabem na janela)"

pg_round() {  # $1 = valor de synchronous_commit
  pg -c "SET client_min_messages = warning" \
     -c "DROP TABLE IF EXISTS durable_events" -c "CREATE TABLE durable_events (id int PRIMARY KEY, note text NOT NULL)" \
     -c "DROP PROCEDURE IF EXISTS durable_writer(text)" \
     -c "CREATE PROCEDURE durable_writer(p_mode text) AS \$\$
         BEGIN
             FOR i IN 1..10000000 LOOP
                 PERFORM set_config('synchronous_commit', p_mode, true);
                 INSERT INTO durable_events VALUES (i, 'x');
                 COMMIT;
                 RAISE NOTICE '%', i;      -- a confirmação que o cliente recebe
                 PERFORM pg_sleep(0.001);  -- ritmo de ~1.000 transações por segundo
             END LOOP;
         END; \$\$ LANGUAGE plpgsql"
  pg -c "CALL durable_writer('$1')" >/dev/null 2>"$work/pg_$1.log" &
  sleep 3
  crash postgres
  wait
  local acked stored
  acked="$(last_ack "$work/pg_$1.log")"
  stored="$(pg -Atc "SELECT coalesce(max(id), 0) FROM durable_events")"
  echo "    synchronous_commit = $1: última confirmação recebida = $acked; última linha gravada = $stored; confirmadas e perdidas = $((acked > stored ? acked - stored : 0))"
  [[ "$1" == "on" && "$acked" -gt "$stored" ]] && fail "com synchronous_commit = on nenhuma transação confirmada pode se perder"
  return 0
}
echo "[postgresql]"
pg_round on
pg_round off

my_round() {  # $1 = valor de innodb_flush_log_at_trx_commit
  my -e "SET GLOBAL innodb_flush_log_at_trx_commit = $1; DROP TABLE IF EXISTS durable_events; CREATE TABLE durable_events (id INT PRIMARY KEY, note VARCHAR(50) NOT NULL) ENGINE = InnoDB;"
  # um INSERT em autocommit por linha; o SELECT seguinte é a confirmação que o cliente recebe
  seq 1 10000000 | sed 's/.*/INSERT INTO durable_events VALUES (&, "x"); SELECT &;/' \
    | "${compose[@]}" exec -T -e MYSQL_PWD=lab mysql mysql -uroot -N -B --unbuffered lab >"$work/my_$1.log" 2>/dev/null &
  sleep 3
  crash mysql
  wait
  local acked stored
  acked="$(last_ack "$work/my_$1.log")"
  stored="$(my -e "SELECT COALESCE(MAX(id), 0) FROM durable_events")"
  echo "    innodb_flush_log_at_trx_commit = $1: última confirmação recebida = $acked; última linha gravada = $stored; confirmadas e perdidas = $((acked > stored ? acked - stored : 0))"
  [[ "$1" == "1" && "$acked" -gt "$stored" ]] && fail "com innodb_flush_log_at_trx_commit = 1 nenhuma transação confirmada pode se perder"
  return 0
}
echo "[mysql]"
my_round 1
my_round 2
my_round 0
echo "    valor depois de reiniciar (SET GLOBAL não sobrevive ao restart): $(my -e "SELECT @@innodb_flush_log_at_trx_commit")"

mongo_round() {  # $1 = true | false (j)
  mongo --eval 'db.durable_events.drop(); db.createCollection("durable_events");' >/dev/null
  mongo --eval "for (let i = 1; i <= 10000000; i += 1) { db.durable_events.insertOne({ _id: i }, { writeConcern: { w: 1, j: $1 } }); print(i); }" \
    >"$work/mongo_$1.log" 2>/dev/null &
  sleep 3
  crash mongodb
  wait
  local acked stored
  acked="$(last_ack "$work/mongo_$1.log")"
  stored="$(mongo --eval 'const last = db.durable_events.find().sort({ _id: -1 }).limit(1).toArray(); print(last.length ? last[0]._id : 0)')"
  echo "    { w: 1, j: $1 }: última confirmação recebida = $acked; último documento gravado = $stored; confirmados e perdidos = $((acked > stored ? acked - stored : 0))"
  [[ "$1" == "true" && "$acked" -gt "$stored" ]] && fail "com j: true nenhuma escrita confirmada pode se perder"
  return 0
}
echo "[mongodb]"
mongo_round true
mongo_round false

rm -rf "$work"
echo
if [[ $failures -gt 0 ]]; then
  echo "FALHOU: $failures conferência(s) não bateram"
  exit 1
fi
echo "OK: todas as conferências bateram"
