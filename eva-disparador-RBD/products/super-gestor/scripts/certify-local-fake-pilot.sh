#!/usr/bin/env bash
# Certifica o candidato atual apenas em Docker local e somente com providers FAKE.
# Requer confirmação explícita e remove todos os recursos temporários ao sair.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIRMATION="${CONFIRM_LOCAL_FAKE_PILOT:-}"
REQUIRED_CONFIRMATION="I_CONFIRM_FAKE_ONLY"
EXAMPLE_ENV="${ROOT}/deploy/.env.pilot.example"
REAL_ENV="${ROOT}/deploy/.env.pilot"
COMPOSE_SOURCE="${ROOT}/deploy/docker-compose.pilot.yml"

fail() {
  printf 'FALHOU: %s\n' "$*" >&2
  exit 1
}

[[ "$CONFIRMATION" == "$REQUIRED_CONFIRMATION" ]] ||
  fail "Defina CONFIRM_LOCAL_FAKE_PILOT=${REQUIRED_CONFIRMATION}."
[[ "${APP_ENV:-}" != "production" ]] || fail "APP_ENV=production é proibido neste roteiro."
[[ -f "$EXAMPLE_ENV" ]] || fail "Ambiente FAKE versionado não encontrado."
[[ -f "$COMPOSE_SOURCE" ]] || fail "Compose do piloto não encontrado."
[[ ! -e "$REAL_ENV" ]] || fail "deploy/.env.pilot é proibido na certificação local FAKE."
[[ ! -n "${DOCKER_HOST:-}" ]] || fail "DOCKER_HOST externo é proibido."
[[ ! -n "${DOCKER_CONTEXT:-}" ]] || fail "DOCKER_CONTEXT externo é proibido."
[[ ! -n "${DOCKER_TLS_VERIFY:-}" ]] || fail "DOCKER_TLS_VERIFY é proibido."
[[ ! -n "${DOCKER_CERT_PATH:-}" ]] || fail "DOCKER_CERT_PATH é proibido."
command -v docker >/dev/null 2>&1 || fail "Docker não está disponível."
command -v git >/dev/null 2>&1 || fail "Git não está disponível."
command -v python3 >/dev/null 2>&1 || fail "python3 não está disponível para a limpeza segura."

grep -Fxq 'PAGLOG_MODE=fake' "$EXAMPLE_ENV" || fail "Paglog não está fixado em fake."
grep -Fxq 'MOBIMEDICAL_MODE=fake' "$EXAMPLE_ENV" || fail "MobiMedical não está fixado em fake."
grep -Fxq 'SIGNATURE_MODE=fake' "$EXAMPLE_ENV" || fail "Assinatura não está fixada em fake."
grep -Fxq 'NOTIFICATION_MODE=fake' "$EXAMPLE_ENV" || fail "Notificações não estão fixadas em fake."
grep -Fxq 'VITE_USE_MOCKS=true' "$EXAMPLE_ENV" || fail "Web não está fixado em mocks."
grep -Fxq 'PROVISION_DRY_RUN=true' "$EXAMPLE_ENV" || fail "Provisionamento não está em dry-run."

docker_context="$(docker context show)"
docker_endpoint="$(docker context inspect "$docker_context" --format '{{(index .Endpoints "docker").Host}}')"
[[ "$docker_endpoint" == unix://* ]] ||
  fail "O contexto Docker deve apontar para socket Unix local; recebido: ${docker_endpoint}."
for base_image in node:22-alpine nginx:1.27-alpine; do
  docker image inspect "$base_image" >/dev/null 2>&1 ||
    fail "Imagem-base ${base_image} ausente; este roteiro não baixa imagens."
done

git -C "$ROOT" diff --quiet || fail "Há alterações não commitadas; certifique um candidato Git limpo."
git -C "$ROOT" diff --cached --quiet || fail "Há alterações preparadas; certifique um candidato Git limpo."
[[ -z "$(git -C "$ROOT" ls-files --others --exclude-standard)" ]] ||
  fail "Há arquivos não rastreados; certifique um candidato Git limpo."

candidate_sha="$(git -C "$ROOT" rev-parse --verify HEAD)"
candidate_short="$(git -C "$ROOT" rev-parse --short=12 HEAD)"
project="yatta-super-gestor-fake-cert-${candidate_short}-$$"
compose_file="${ROOT}/deploy/.compose-${project}.yml"
web_image="yatta-super-gestor-fake-cert-${candidate_short}-web:latest"
mock_image="yatta-super-gestor-fake-cert-${candidate_short}-mock-api:latest"
started=0

run_compose() {
  env -i "PATH=${PATH}" "HOME=${HOME}" docker compose \
    --project-name "$project" --file "$compose_file" "$@"
}

cleanup() {
  status=$?
  if [[ "$started" == 1 ]]; then
    run_compose down --remove-orphans --volumes >/dev/null 2>&1 || true
  fi
  python3 - "$compose_file" <<'PY'
from pathlib import Path
import sys
Path(sys.argv[1]).unlink(missing_ok=True)
PY
  exit "$status"
}
trap cleanup EXIT INT TERM

cat > "$compose_file" <<EOF_COMPOSE
services:
  mock-api:
    build:
      context: ..
      dockerfile: apps/mock-api/Dockerfile
    image: ${mock_image}
    env_file:
      - .env.pilot.example
    expose:
      - "8787"
    healthcheck:
      test: ["CMD-SHELL", "wget -q -O /dev/null http://127.0.0.1:8787/health || exit 1"]
      interval: 5s
      timeout: 3s
      retries: 6
      start_period: 5s
    networks:
      - pilot-internal
  web:
    build:
      context: ..
      dockerfile: apps/web/Dockerfile
      args:
        VITE_USE_MOCKS: "true"
        VITE_API_URL: "/api"
        NGINX_CONF: apps/web/nginx.mock-api.conf
    image: ${web_image}
    environment:
      VITE_USE_MOCKS: "true"
      VITE_API_URL: "/api"
    expose:
      - "80"
    depends_on:
      mock-api:
        condition: service_healthy
    healthcheck:
      test: ["CMD-SHELL", "wget -q -O /dev/null http://127.0.0.1/ || exit 1"]
      interval: 5s
      timeout: 3s
      retries: 6
      start_period: 5s
    networks:
      - pilot-internal
networks:
  pilot-internal:
    internal: true
EOF_COMPOSE

printf 'Certificando candidato %s em Docker local FAKE.\n' "$candidate_sha"
run_compose config --quiet
run_compose build --pull=false
run_compose up --detach --no-build
started=1

web_id="$(run_compose ps --quiet web)"
mock_id="$(run_compose ps --quiet mock-api)"
[[ -n "$web_id" && -n "$mock_id" ]] || fail "Unidades temporárias não foram iniciadas."

for attempt in {1..10}; do
  web_health="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}missing{{end}}' "$web_id")"
  mock_health="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}missing{{end}}' "$mock_id")"
  [[ "$web_health" == healthy && "$mock_health" == healthy ]] && break
  sleep 3
done
[[ "$web_health" == healthy ]] || fail "Web não alcançou estado healthy."
[[ "$mock_health" == healthy ]] || fail "Mock API não alcançou estado healthy."

network="${project}_pilot-internal"
[[ "$(docker network inspect --format '{{.Internal}}' "$network")" == true ]] ||
  fail "A rede temporária não é interna."
for service in web mock-api; do
  container_id="$(run_compose ps --quiet "$service")"
  [[ -z "$(docker port "$container_id")" ]] || fail "${service} publicou porta no host."
  bindings="$(docker inspect --format '{{json .HostConfig.PortBindings}}' "$container_id")"
  [[ "$bindings" == null || "$bindings" == '{}' ]] || fail "${service} possui bindings de porta."
  networks="$(docker inspect --format '{{range $name, $_ := .NetworkSettings.Networks}}{{$name}}{{"\\n"}}{{end}}' "$container_id")"
  [[ "$networks" == "$network" ]] || fail "${service} possui rede diferente da rede interna temporária."
done

homepage_status="$(run_compose exec -T web wget -S -O /dev/null http://127.0.0.1/ 2>&1 | awk '/HTTP\// {code=$2} END {print code}')"
[[ "$homepage_status" == 200 ]] || fail "Homepage interna retornou HTTP ${homepage_status:-indefinido}."
health_payload="$(run_compose exec -T web wget -q -O - http://127.0.0.1/api/health)"
case "$health_payload" in
  *'"status":"healthy"'*'"mode":"fake"'*'"paglog":"fake-paglog"'*'"signature":"fake-signature"'*'"mobimedical":"fake-mobimedical"'*) ;;
  *) fail "Health não confirmou todos os guardrails FAKE." ;;
esac
mock_health_payload="$(run_compose exec -T mock-api wget -q -O - http://127.0.0.1:8787/health)"
[[ "$mock_health_payload" == *'"mode":"fake"'* ]] || fail "Mock API não declarou modo fake."

printf 'OK: candidato %s certificado localmente em modo FAKE; recursos temporários serão removidos.\n' \
  "$candidate_sha"
