#!/usr/bin/env bash
# Alerta de saúde do super-gestor (frente L24). Só lê: nunca grava no banco,
# nunca chama worker nem provedor.
#
# Uso:
#   scripts/super-gestor-healthcheck.sh [--env-file <arquivo>] [--state-file <arquivo>]
#
# Alerta (saída 1) quando:
#   * o health público não responde 200 com status "ok";
#   * o health detalhado não responde 200 (banco fora);
#   * alguma integração não está HEALTHY (desligue com ALERT_ON_DEGRADED=0);
#   * a fila de falhas (failureQueue) cresceu desde a última checagem, ou passou
#     de MAX_FAILURE_QUEUE (quando definido);
#   * há rotinas atrasadas além de MAX_LATE_JOBS (padrão 0): sinal de que o
#     agendador (pg_cron ou cron da VPS) parou;
#   * há rotinas travadas há mais de 30 minutos.
#
# Arquivo de ambiente FORA do repositório (padrão /etc/super-gestor/healthcheck.env,
# chmod 600):
#   SUPABASE_URL=https://<project-ref>.supabase.co
#   HEALTH_CHECK_SECRET=<o mesmo valor cadastrado na Edge Function health>
#   ALERT_WEBHOOK_URL=<opcional: webhook que recebe {"text": ..., "content": ...}>
#   MAX_FAILURE_QUEUE=<opcional>
#   MAX_LATE_JOBS=0
#   ALERT_ON_DEGRADED=1
#
# Cron sugerido (a cada 10 minutos):
#   */10 * * * * <repo>/products/super-gestor/scripts/super-gestor-healthcheck.sh >>/var/log/super-gestor-health.log 2>&1
set -euo pipefail

ENV_FILE="${SUPER_GESTOR_HEALTH_ENV:-/etc/super-gestor/healthcheck.env}"
STATE_FILE="${SUPER_GESTOR_HEALTH_STATE:-/var/lib/super-gestor/healthcheck.state}"

usage() {
  sed -n '2,31p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --env-file)
      [[ $# -ge 2 ]] || { echo "Falta o caminho depois de --env-file." >&2; exit 2; }
      ENV_FILE="$2"
      shift
      ;;
    --state-file)
      [[ $# -ge 2 ]] || { echo "Falta o caminho depois de --state-file." >&2; exit 2; }
      STATE_FILE="$2"
      shift
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "Opção desconhecida: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

command -v curl >/dev/null 2>&1 || { echo "curl não está disponível." >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "jq não está disponível (apt install jq)." >&2; exit 1; }
[[ -f "$ENV_FILE" ]] || { echo "Arquivo de ambiente não encontrado: $ENV_FILE" >&2; exit 1; }

# Lê só as chaves conhecidas; nada do arquivo é executado.
SUPABASE_URL=""
HEALTH_CHECK_SECRET=""
ALERT_WEBHOOK_URL=""
MAX_FAILURE_QUEUE="${MAX_FAILURE_QUEUE:-}"
MAX_LATE_JOBS="${MAX_LATE_JOBS:-0}"
ALERT_ON_DEGRADED="${ALERT_ON_DEGRADED:-1}"
while IFS= read -r line || [[ -n "$line" ]]; do
  line="${line%$'\r'}"
  case "$line" in
    SUPABASE_URL=*) SUPABASE_URL="${line#*=}" ;;
    HEALTH_CHECK_SECRET=*) HEALTH_CHECK_SECRET="${line#*=}" ;;
    ALERT_WEBHOOK_URL=*) ALERT_WEBHOOK_URL="${line#*=}" ;;
    MAX_FAILURE_QUEUE=*) MAX_FAILURE_QUEUE="${line#*=}" ;;
    MAX_LATE_JOBS=*) MAX_LATE_JOBS="${line#*=}" ;;
    ALERT_ON_DEGRADED=*) ALERT_ON_DEGRADED="${line#*=}" ;;
  esac
done <"$ENV_FILE"
SUPABASE_URL="${SUPABASE_URL%/}"

[[ "$SUPABASE_URL" =~ ^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?$ ]] ||
  { echo "SUPABASE_URL ausente ou sem HTTPS em $ENV_FILE." >&2; exit 1; }
[[ -n "$HEALTH_CHECK_SECRET" ]] || { echo "HEALTH_CHECK_SECRET ausente em $ENV_FILE." >&2; exit 1; }
[[ "$MAX_LATE_JOBS" =~ ^[0-9]+$ ]] || MAX_LATE_JOBS=0
[[ -z "$MAX_FAILURE_QUEUE" || "$MAX_FAILURE_QUEUE" =~ ^[0-9]+$ ]] || MAX_FAILURE_QUEUE=""

HEALTH_URL="$SUPABASE_URL/functions/v1/gestor-health"
stamp() { date -u +%Y-%m-%dT%H:%M:%SZ; }
ALERTS=()
alert() { ALERTS+=("$1"); }

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

# 1. Health público (sem segredo).
public_status="$(curl --silent --show-error --max-time 15 \
  --output "$TMP_DIR/public.json" --write-out '%{http_code}' "$HEALTH_URL" || true)"
if [[ "$public_status" != "200" ]] ||
  [[ "$(jq -r '.status // empty' "$TMP_DIR/public.json" 2>/dev/null || true)" != "ok" ]]; then
  alert "health público falhou (HTTP ${public_status:-000})"
fi

# 2. Health detalhado (segredo pela entrada padrão, fora da lista de processos).
detail_status="$(printf 'Authorization: Bearer %s\n' "$HEALTH_CHECK_SECRET" |
  curl --silent --show-error --max-time 20 --header @- \
    --output "$TMP_DIR/detail.json" --write-out '%{http_code}' "$HEALTH_URL" || true)"

failure_queue=""
if [[ "$detail_status" != "200" ]]; then
  alert "health detalhado falhou (HTTP ${detail_status:-000})"
elif ! jq -e '.integrations' "$TMP_DIR/detail.json" >/dev/null 2>&1; then
  alert "health detalhado sem detalhe: confira HEALTH_CHECK_SECRET"
else
  status="$(jq -r '.status // "?"' "$TMP_DIR/detail.json")"
  if [[ "$status" != "healthy" && "$ALERT_ON_DEGRADED" != "0" ]]; then
    bad="$(jq -r '[.integrations[] | select(.status != "HEALTHY") | "\(.provider)=\(.status)"] | join(", ")' "$TMP_DIR/detail.json")"
    alert "integrações fora do normal: ${bad:-$status}"
  fi

  if jq -e '.scheduler' "$TMP_DIR/detail.json" >/dev/null 2>&1; then
    failure_queue="$(jq -r '.scheduler.failureQueue // 0' "$TMP_DIR/detail.json")"
    late="$(jq -r '.scheduler.scheduledJobsLate // 0' "$TMP_DIR/detail.json")"
    stuck="$(jq -r '.scheduler.scheduledJobsStuck // 0' "$TMP_DIR/detail.json")"
    dead="$(jq -r '.scheduler.deadLettersOpen // 0' "$TMP_DIR/detail.json")"
    failed_runs="$(jq -r '.scheduler.jobRunsFailed24h // 0' "$TMP_DIR/detail.json")"

    previous=""
    if [[ -f "$STATE_FILE" ]]; then
      previous="$(sed -n 's/^failureQueue=\([0-9][0-9]*\)$/\1/p' "$STATE_FILE" | head -n 1)"
    fi
    if [[ -n "$previous" && "$failure_queue" -gt "$previous" ]]; then
      alert "fila de falhas cresceu: $previous -> $failure_queue (dead letters $dead, rotinas com falha em 24h $failed_runs)"
    fi
    if [[ -n "$MAX_FAILURE_QUEUE" && "$failure_queue" -gt "$MAX_FAILURE_QUEUE" ]]; then
      alert "fila de falhas acima do limite: $failure_queue > $MAX_FAILURE_QUEUE"
    fi
    if [[ "$late" -gt "$MAX_LATE_JOBS" ]]; then
      alert "$late rotina(s) atrasada(s) há mais de 30 min: o agendador pode estar parado"
    fi
    if [[ "$stuck" -gt 0 ]]; then
      alert "$stuck rotina(s) travada(s) há mais de 30 min"
    fi
  else
    alert "health sem resumo do agendador: publique a função health e a migration 202610190040"
  fi
fi

if [[ -n "$failure_queue" ]]; then
  mkdir -p "$(dirname "$STATE_FILE")"
  printf 'failureQueue=%s\ncheckedAt=%s\n' "$failure_queue" "$(stamp)" >"$STATE_FILE"
fi

if [[ ${#ALERTS[@]} -eq 0 ]]; then
  echo "$(stamp) OK: health respondeu; fila de falhas ${failure_queue:-?}; sem rotinas atrasadas."
  exit 0
fi

message="super-gestor ($SUPABASE_URL): $(IFS='; '; echo "${ALERTS[*]}")"
echo "$(stamp) ALERTA: $message" >&2
if [[ -n "$ALERT_WEBHOOK_URL" ]]; then
  if [[ "$ALERT_WEBHOOK_URL" != https://* ]]; then
    echo "$(stamp) ALERT_WEBHOOK_URL sem HTTPS; alerta não enviado." >&2
  else
    jq -n --arg text "$message" '{text: $text, content: $text}' |
      curl --silent --show-error --max-time 15 --output /dev/null \
        --header 'Content-Type: application/json' --data @- "$ALERT_WEBHOOK_URL" ||
      echo "$(stamp) falha ao enviar o alerta ao webhook." >&2
  fi
fi
exit 1
