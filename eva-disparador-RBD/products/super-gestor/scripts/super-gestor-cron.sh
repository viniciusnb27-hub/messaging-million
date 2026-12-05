#!/usr/bin/env bash
# Chama um worker do super-gestor a partir do cron da VPS. É a alternativa ao
# pg_cron + pg_net (app.schedule_super_gestor_worker, migration 202610190040):
# use UMA das duas opções, nunca as duas para o mesmo worker.
#
# Uso:
#   scripts/super-gestor-cron.sh [--env-file <arquivo>] [--dry-run] <worker>
#   scripts/super-gestor-cron.sh [--env-file <arquivo>] --print-crontab
#
# Workers: scheduled-jobs-worker, integration-worker, outbox-worker,
#          notification-worker, workflow-worker, rental-operations
# No projeto da EVA cada worker é publicado com o prefixo gestor-
# (ex.: gestor-outbox-worker); aqui se informa o nome curto.
#
# Arquivo de ambiente FORA do repositório (padrão /etc/super-gestor/cron.env,
# dono root, chmod 600), só com estas linhas:
#   SUPABASE_URL=https://<project-ref>.supabase.co
#   INTERNAL_API_HMAC_SECRET=<o mesmo valor cadastrado nas Edge Functions>
#
# O segredo vai para o curl pela entrada padrão (não aparece na lista de
# processos nem no log). Cada worker tem trava própria (flock): se a chamada
# anterior ainda estiver rodando, esta é pulada. Detalhes:
# docs/50_SUPER_GESTOR_AGENDADOR.md.
set -euo pipefail

SCRIPT_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
ENV_FILE="${SUPER_GESTOR_CRON_ENV:-/etc/super-gestor/cron.env}"
LOCK_DIR="${SUPER_GESTOR_LOCK_DIR:-/tmp}"
DRY_RUN=false
PRINT_CRONTAB=false
WORKER=""

usage() {
  sed -n '2,22p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

# worker|frequência sugerida|corpo JSON. Mesma lista de app.scheduler_worker_targets().
TARGETS=(
  'scheduled-jobs-worker|*/5 * * * *|{}'
  'integration-worker|*/5 * * * *|{}'
  'outbox-worker|*/2 * * * *|{}'
  'notification-worker|*/5 * * * *|{}'
  'workflow-worker|*/5 * * * *|{}'
  'rental-operations|0 * * * *|{"action":"run-schedule"}'
)

while [[ $# -gt 0 ]]; do
  case "$1" in
    --env-file)
      [[ $# -ge 2 ]] || { echo "Falta o caminho depois de --env-file." >&2; exit 2; }
      ENV_FILE="$2"
      shift
      ;;
    --dry-run) DRY_RUN=true ;;
    --print-crontab) PRINT_CRONTAB=true ;;
    -h | --help)
      usage
      exit 0
      ;;
    -*)
      echo "Opção desconhecida: $1" >&2
      usage >&2
      exit 2
      ;;
    *)
      [[ -z "$WORKER" ]] || { echo "Informe só um worker." >&2; exit 2; }
      WORKER="$1"
      ;;
  esac
  shift
done

if [[ "$PRINT_CRONTAB" == true ]]; then
  echo "# super-gestor: workers pela VPS (crontab -e do usuário que lê $ENV_FILE)."
  echo "# Comece só pelo scheduled-jobs-worker; ligue os outros quando a frente pedir."
  for item in "${TARGETS[@]}"; do
    IFS='|' read -r name schedule _body <<<"$item"
    prefix=""
    [[ "$name" == "scheduled-jobs-worker" ]] || prefix="# "
    printf '%s%s %s --env-file %s %s >>/var/log/super-gestor-cron.log 2>&1\n' \
      "$prefix" "$schedule" "$SCRIPT_PATH" "$ENV_FILE" "$name"
  done
  exit 0
fi

[[ -n "$WORKER" ]] || { usage >&2; exit 2; }

BODY=""
for item in "${TARGETS[@]}"; do
  IFS='|' read -r name _schedule body <<<"$item"
  if [[ "$name" == "$WORKER" ]]; then
    BODY="$body"
  fi
done
[[ -n "$BODY" ]] || { echo "Worker não permitido: $WORKER" >&2; exit 2; }

[[ -f "$ENV_FILE" ]] || { echo "Arquivo de ambiente não encontrado: $ENV_FILE" >&2; exit 1; }
if command -v stat >/dev/null 2>&1; then
  mode="$(stat -c '%a' "$ENV_FILE" 2>/dev/null || true)"
  if [[ -n "$mode" && "${mode: -1}" != "0" ]]; then
    echo "Aviso: $ENV_FILE pode ser lido por outros usuários (chmod 600)." >&2
  fi
fi

# Lê só as chaves conhecidas; nada do arquivo é executado.
SUPABASE_URL=""
INTERNAL_API_HMAC_SECRET=""
while IFS= read -r line || [[ -n "$line" ]]; do
  line="${line%$'\r'}"
  case "$line" in
    SUPABASE_URL=*) SUPABASE_URL="${line#SUPABASE_URL=}" ;;
    INTERNAL_API_HMAC_SECRET=*) INTERNAL_API_HMAC_SECRET="${line#INTERNAL_API_HMAC_SECRET=}" ;;
  esac
done <"$ENV_FILE"
SUPABASE_URL="${SUPABASE_URL%/}"

[[ "$SUPABASE_URL" =~ ^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?$ ]] ||
  { echo "SUPABASE_URL ausente ou sem HTTPS em $ENV_FILE." >&2; exit 1; }
[[ -n "$INTERNAL_API_HMAC_SECRET" ]] ||
  { echo "INTERNAL_API_HMAC_SECRET ausente em $ENV_FILE." >&2; exit 1; }

URL="$SUPABASE_URL/functions/v1/gestor-$WORKER"
stamp() { date -u +%Y-%m-%dT%H:%M:%SZ; }

if [[ "$DRY_RUN" == true ]]; then
  echo "$(stamp) dry-run: POST $URL corpo=$BODY (Authorization: Bearer ***)"
  exit 0
fi

command -v curl >/dev/null 2>&1 || { echo "curl não está disponível." >&2; exit 1; }

run_call() {
  local output status summary
  output="$(mktemp)"
  status="$(printf 'Authorization: Bearer %s\n' "$INTERNAL_API_HMAC_SECRET" |
    curl --silent --show-error --max-time 120 \
      --header @- \
      --header 'Content-Type: application/json' \
      --data "$BODY" \
      --output "$output" \
      --write-out '%{http_code}' \
      "$URL" || true)"
  summary="$(head -c 500 "$output" | tr -d '\n')"
  rm -f "$output"
  echo "$(stamp) $WORKER HTTP ${status:-000} $summary"
  [[ "$status" =~ ^2 ]]
}

if command -v flock >/dev/null 2>&1; then
  exec 9>"$LOCK_DIR/super-gestor-cron-$WORKER.lock"
  if ! flock -n 9; then
    echo "$(stamp) $WORKER: chamada anterior ainda rodando; pulando."
    exit 0
  fi
fi

run_call
