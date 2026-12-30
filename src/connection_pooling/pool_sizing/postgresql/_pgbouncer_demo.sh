#!/usr/bin/env bash
# Dimensionar o pool · PostgreSQL · pooler externo (PgBouncer em modo transaction)
#
# Muitas instâncias da aplicação, cada uma com o seu pool, somam mais conexões
# do que o banco aceita. O pooler externo fica entre as aplicações e o banco:
# aceita muitas conexões de cliente e as atende com poucas conexões de
# servidor. Este script sobe um PgBouncer avulso na rede do docker compose,
# roda _pgbouncer_demo.py contra ele e o remove no fim.
#
# Fica fora de tools/verify (o nome começa com "_") porque o PgBouncer não é
# um serviço do docker-compose.yml do repositório.
#
# Rodar: src/connection_pooling/pool_sizing/postgresql/_pgbouncer_demo.sh
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../../../.."

project="${COMPOSE_PROJECT_NAME:-database-diradamento}"
name="${project}_pgbouncer_demo"
trap 'docker rm -f "$name" >/dev/null 2>&1' EXIT

docker rm -f "$name" >/dev/null 2>&1 || true
docker run -d --name "$name" --network "${project}_default" -p 127.0.0.1::5432 \
  -e DB_HOST=postgres -e DB_PORT=5432 -e DB_NAME=lab -e DB_USER=lab -e DB_PASSWORD=lab \
  -e AUTH_TYPE=scram-sha-256 -e ADMIN_USERS=lab \
  -e POOL_MODE=transaction -e DEFAULT_POOL_SIZE=5 -e MAX_CLIENT_CONN=500 \
  edoburu/pgbouncer:latest >/dev/null

PGBOUNCER_PORT="$(docker port "$name" 5432/tcp | head -1 | cut -d: -f2)"
export PGBOUNCER_PORT
for _ in $(seq 1 50); do
  (exec 3<>"/dev/tcp/127.0.0.1/$PGBOUNCER_PORT") 2>/dev/null && break
  sleep 0.2
done

uv run --quiet src/connection_pooling/pool_sizing/postgresql/_pgbouncer_demo.py
