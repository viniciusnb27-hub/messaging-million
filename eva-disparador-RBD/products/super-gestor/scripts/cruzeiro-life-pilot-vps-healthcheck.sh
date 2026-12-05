#!/usr/bin/env bash
set -euo pipefail

# Read-only post-deploy verifier for the isolated Cruzeiro Life pilot.
# It never creates routes, restarts containers, changes DNS, or calls providers.

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
COMPOSE_FILE="${ROOT}/deploy/docker-compose.pilot.yml"
ENV_FILE="${ROOT}/deploy/.env.pilot"
PILOT_URL="${PILOT_URL:-}"

fail() {
  echo "FALHOU: $*" >&2
  exit 1
}

[[ -n "$PILOT_URL" ]] || fail "Defina PILOT_URL com a URL HTTPS do piloto."
[[ "$PILOT_URL" == https://* ]] || fail "PILOT_URL deve usar HTTPS."
[[ -f "$COMPOSE_FILE" ]] || fail "Compose do piloto não encontrado."
[[ -f "$ENV_FILE" ]] || fail "Arquivo de ambiente do piloto não encontrado."
command -v docker >/dev/null 2>&1 || fail "Docker não está disponível."
command -v curl >/dev/null 2>&1 || fail "curl não está disponível."

cd "$ROOT"
docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" config --quiet

for service in web mock-api; do
  container_id="$(docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" ps -q "$service")"
  [[ -n "$container_id" ]] || fail "Serviço ${service} não está em execução."
  health="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}missing{{end}}' "$container_id")"
  [[ "$health" == "healthy" ]] || fail "Serviço ${service} não está saudável (${health})."
done

homepage_status="$(curl --fail --silent --show-error --max-time 10 --output /dev/null --write-out '%{http_code}' "${PILOT_URL}/")"
[[ "$homepage_status" == "200" ]] || fail "Homepage retornou HTTP ${homepage_status}."

health_payload="$(curl --fail --silent --show-error --max-time 10 "${PILOT_URL}/api/health")"
[[ "$health_payload" == *'"status":"healthy"'* ]] || fail "API não declarou status saudável."
[[ "$health_payload" == *'"mode":"fake"'* ]] || fail "API não está em modo fake."
[[ "$health_payload" == *'"paglog":"fake-paglog"'* ]] || fail "Paglog não está fake."
[[ "$health_payload" == *'"signature":"fake-signature"'* ]] || fail "Assinatura não está fake."
[[ "$health_payload" == *'"mobimedical":"fake-mobimedical"'* ]] || fail "MobiMedical não está fake."

echo "OK: compose válido; web e mock-api healthy; HTTPS e /api/health confirmados em modo fake."
