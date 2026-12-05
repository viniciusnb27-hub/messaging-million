#!/usr/bin/env bash
set -euo pipefail

# Read-only smoke test for the isolated fake pilot after it is already up.
# It never starts, stops, rebuilds, publishes, or reconfigures any service.

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
COMPOSE_FILE="${ROOT}/deploy/docker-compose.pilot.yml"
ENV_FILE="${ROOT}/deploy/.env.pilot"
HEALTHCHECK="${ROOT}/scripts/cruzeiro-life-pilot-vps-healthcheck.sh"
PILOT_URL="${PILOT_URL:-}"

fail() {
  echo "FALHOU: $*" >&2
  exit 1
}

[[ -n "$PILOT_URL" ]] || fail "Defina PILOT_URL com a URL HTTPS do piloto."
[[ "$PILOT_URL" == https://* ]] || fail "PILOT_URL deve usar HTTPS."
[[ -f "$COMPOSE_FILE" ]] || fail "Compose do piloto não encontrado."
[[ -f "$ENV_FILE" ]] || fail "Arquivo de ambiente do piloto não encontrado."
[[ -x "$HEALTHCHECK" ]] || fail "Healthcheck do piloto não está executável."
command -v docker >/dev/null 2>&1 || fail "Docker não está disponível."
command -v curl >/dev/null 2>&1 || fail "curl não está disponível."

PILOT_URL="$PILOT_URL" bash "$HEALTHCHECK"

cd "$ROOT"
for service in web mock-api; do
  container_id="$(docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" ps -q "$service")"
  [[ -n "$container_id" ]] || fail "Serviço ${service} não está em execução."

  published_ports="$(docker port "$container_id")"
  [[ -z "$published_ports" ]] || fail "Serviço ${service} possui porta publicada: ${published_ports}."

  port_bindings="$(docker inspect --format '{{json .HostConfig.PortBindings}}' "$container_id")"
  [[ "$port_bindings" == "null" || "$port_bindings" == "{}" ]] ||
    fail "Serviço ${service} possui bindings de porta inesperados."
done

mock_api_id="$(docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" ps -q mock-api)"
mock_networks="$(docker inspect --format '{{range $name, $_ := .NetworkSettings.Networks}}{{$name}}{{"\n"}}{{end}}' "$mock_api_id")"
[[ "$mock_networks" == *"_pilot-internal"* ]] || fail "Mock API não está na rede interna do piloto."
[[ "$mock_networks" != *"easypanel"* ]] || fail "Mock API não deve estar na rede externa easypanel."

for route in / /clientes /vendas /produtos /contratos /segunda-via; do
  status="$(curl --fail --silent --show-error --max-time 10 --output /dev/null --write-out '%{http_code}' "${PILOT_URL}${route}")"
  [[ "$status" == "200" ]] || fail "Rota ${route} retornou HTTP ${status}."
done

echo "OK: health fake, rotas essenciais e ausência de portas publicadas confirmados."
