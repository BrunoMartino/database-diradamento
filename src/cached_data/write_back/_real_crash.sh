#!/usr/bin/env bash
# Write-back · a morte de verdade do cache
#
# Os main.* simulam a perda apagando chaves, para não derrubar o Redis que os
# outros exemplos usam. Este script mata um Redis de verdade e mostra o que
# sobra da escrita confirmada (valor + marca de dirty) em cada situação:
#
#   1. configuração padrão da imagem, processo morto com SIGKILL
#   2. configuração padrão, parada limpa (SIGTERM)
#   3. log de escrita ligado (AOF com fsync a cada comando), SIGKILL
#   4. cache cheio (maxmemory), com volatile-lru e com allkeys-lru, sem ninguém morrer
#
# Usa containers próprios e descartáveis, criados e removidos aqui: não toca
# nos serviços do docker-compose. Não faz parte de tools/verify.
#
# Rodar: src/cached_data/write_back/_real_crash.sh
set -euo pipefail

IMAGE=redis:7-alpine
PREFIX="wb-crash-$$"
checks=0

cleanup() { docker rm -f "$PREFIX-rdb" "$PREFIX-aof" "$PREFIX-lru" >/dev/null 2>&1 || true; }
trap cleanup EXIT

check() { # check <obtido> <esperado> <mensagem>
  if [[ "$1" != "$2" ]]; then
    echo "    ✘ não confere: $3 (obtido: '$1', esperado: '$2')"
    exit 1
  fi
  checks=$((checks + 1))
  echo "    ✔ $3"
}

cli() { docker exec "$1" redis-cli "${@:2}"; }

wait_ready() {
  for _ in $(seq 1 100); do
    if [[ "$(cli "$1" ping 2>/dev/null)" == "PONG" ]]; then return; fi
    sleep 0.1
  done
  echo "    ✘ o Redis de $1 não respondeu"; exit 1
}

start() { # start <nome> [argumentos do redis-server]
  docker run -d --name "$1" "$IMAGE" redis-server "${@:2}" >/dev/null
  wait_ready "$1"
}

confirmed_write() { # a escrita do write-back: valor sem TTL + marca de dirty
  cli "$1" SET write_back:article:1 500 >/dev/null
  cli "$1" SADD write_back:dirty 1 >/dev/null
}

state() { echo "valor=$(cli "$1" GET write_back:article:1) dirty=$(cli "$1" SCARD write_back:dirty)"; }

sets_per_second() { docker exec "$1" redis-benchmark -q -t set -n 3000 -c 1 | tr '\r' '\n' | awk '/requests per second/ {print int($2)}' | tail -1; }

echo "Write-back · a morte de verdade do cache ($(docker run --rm "$IMAGE" redis-server --version | awk '{print $1, $2, $3}'))"

echo
echo "== 1. Configuração padrão, processo morto com SIGKILL =="
start "$PREFIX-rdb"
echo "    save = $(cli "$PREFIX-rdb" CONFIG GET save | tail -1); appendonly = $(cli "$PREFIX-rdb" CONFIG GET appendonly | tail -1)"
confirmed_write "$PREFIX-rdb"
check "$(state "$PREFIX-rdb")" "valor=500 dirty=1" "escrita confirmada: valor 500 no cache e 1 chave dirty"
docker kill -s KILL "$PREFIX-rdb" >/dev/null
docker start "$PREFIX-rdb" >/dev/null
wait_ready "$PREFIX-rdb"
check "$(state "$PREFIX-rdb")" "valor= dirty=0" "depois do SIGKILL o Redis volta vazio: nem o valor nem a marca de dirty"

echo
echo "== 2. Configuração padrão, parada limpa (SIGTERM) =="
confirmed_write "$PREFIX-rdb"
docker stop "$PREFIX-rdb" >/dev/null
docker start "$PREFIX-rdb" >/dev/null
wait_ready "$PREFIX-rdb"
check "$(state "$PREFIX-rdb")" "valor=500 dirty=1" "na parada limpa o Redis grava um snapshot antes de sair: a escrita sobrevive"
plain_rate=$(sets_per_second "$PREFIX-rdb")

echo
echo "== 3. Log de escrita (appendonly yes, appendfsync always), SIGKILL =="
start "$PREFIX-aof" --appendonly yes --appendfsync always
confirmed_write "$PREFIX-aof"
docker kill -s KILL "$PREFIX-aof" >/dev/null
docker start "$PREFIX-aof" >/dev/null
wait_ready "$PREFIX-aof"
check "$(state "$PREFIX-aof")" "valor=500 dirty=1" "com o log em disco a cada comando, a escrita sobrevive ao SIGKILL"
aof_rate=$(sets_per_second "$PREFIX-aof")
echo "    ~ SETs por segundo, 1 cliente: $plain_rate sem log; $aof_rate com fsync a cada comando"

echo
echo "== 4. Cache cheio (maxmemory de 3 MB), sem ninguém morrer =="
fill() { # fill <prefixo>: 60000 chaves de 200 bytes, sem TTL
  docker exec "$PREFIX-lru" sh -c \
    "seq 1 60000 | awk '{printf \"SET $1:%d %0200d\\r\\n\", \$1, 0}' | redis-cli --pipe" >/dev/null 2>&1 || true
}
evicted() { cli "$PREFIX-lru" INFO stats | tr -d '\r' | awk -F: '/^evicted_keys/ {print $2}'; }
start "$PREFIX-lru" --maxmemory 3mb --maxmemory-policy volatile-lru --save ''
confirmed_write "$PREFIX-lru"
fill a
reply=$(cli "$PREFIX-lru" SET write_back:article:2 501 2>&1 || true)
check "$(cli "$PREFIX-lru" EXISTS write_back:article:1) ${reply%% *} $(evicted)" "1 OOM 0" \
  "volatile-lru: a chave dirty, sem TTL, não é expulsa; com a memória cheia, a escrita nova é recusada com OOM"
cli "$PREFIX-lru" CONFIG SET maxmemory-policy allkeys-lru >/dev/null
fill b
echo "    ~ allkeys-lru, mais 60000 chaves gravadas: $(evicted) chaves expulsas"
check "$(cli "$PREFIX-lru" EXISTS write_back:article:1)" "0" \
  "allkeys-lru: a chave dirty foi expulsa para dar lugar às novas; a escrita confirmada sumiu sem o Redis cair"

echo
echo "OK: $checks conferências"
