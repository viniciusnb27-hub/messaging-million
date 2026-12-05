#!/usr/bin/env bash
# Verificação local completa do EVA Flow (Yatta Super Gestor).
#
# Uso (a partir de qualquer pasta):
#   bash products/super-gestor/scripts/flow-verify.sh
#   pnpm flow:verify                      # dentro de products/super-gestor
#
# Variáveis opcionais:
#   FLOW_SKIP_INSTALL=1     não roda pnpm install
#   FLOW_SKIP_DB=1          não roda supabase start / db reset / pgTAP
#   FLOW_DB_STOP=1          roda supabase stop no fim
#   FLOW_STRICT_FORMAT=1    falha se prettier --check falhar (padrão: só avisa)
#   FLOW_VIRTUAL_STORE_DIR  pasta curta para o virtual store do pnpm (Windows sem
#                           caminhos longos), ex.: C:/pnpm-vs
#
# Só usa Supabase LOCAL (Docker). Nunca aponta para projeto remoto.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

LOG_DIR="${FLOW_LOG_DIR:-$ROOT/.flow-verify}"
mkdir -p "$LOG_DIR"

declare -a RESULTS=()
FAILED=0

run_step() {
  # run_step <nome> <obrigatório:1|0> <comando...>
  local name="$1" required="$2"
  shift 2
  local log="$LOG_DIR/${name//[^a-zA-Z0-9_-]/_}.log"
  printf '\n==> %s\n' "$name"
  if "$@" >"$log" 2>&1; then
    RESULTS+=("PASSA  $name")
    tail -n 5 "$log"
  else
    local code=$?
    tail -n 40 "$log"
    if [[ "$required" == "1" ]]; then
      RESULTS+=("FALHA  $name (exit $code, log: $log)")
      FAILED=1
    else
      RESULTS+=("AVISO  $name (exit $code, log: $log)")
    fi
  fi
}

skip_step() {
  RESULTS+=("PULOU  $1 ($2)")
  printf '\n==> %s: pulado (%s)\n' "$1" "$2"
}

command -v node >/dev/null || { echo "node não encontrado (precisa >= 22)"; exit 1; }
command -v pnpm >/dev/null || corepack enable >/dev/null 2>&1 || true
command -v pnpm >/dev/null || { echo "pnpm não encontrado; rode: corepack enable"; exit 1; }
echo "node $(node -v) | pnpm $(pnpm -v)"

if [[ "${FLOW_SKIP_INSTALL:-0}" != "1" ]]; then
  install_args=(install --frozen-lockfile)
  if [[ -n "${FLOW_VIRTUAL_STORE_DIR:-}" ]]; then
    install_args+=("--config.virtual-store-dir=${FLOW_VIRTUAL_STORE_DIR}")
  fi
  run_step "install (lockfile congelado)" 1 pnpm "${install_args[@]}"
else
  skip_step "install" "FLOW_SKIP_INSTALL=1"
fi

run_step "format:check" "${FLOW_STRICT_FORMAT:-0}" pnpm format:check
run_step "lint" 1 pnpm lint
run_step "typecheck" 1 pnpm typecheck
run_step "test (vitest)" 1 pnpm test
run_step "build" 1 pnpm build
# sql-static-check reescreve o relatório versionado; restaura o conteúdo anterior.
report_backup="$LOG_DIR/SQL_STATIC_REPORT.json.bak"
cp SQL_STATIC_REPORT.json "$report_backup" 2>/dev/null || true
run_step "db:static (SQL estático)" 1 node scripts/sql-static-check.mjs
[[ -f "$report_backup" ]] && cp "$report_backup" SQL_STATIC_REPORT.json && rm -f "$report_backup"

if command -v deno >/dev/null 2>&1; then
  run_step "deno test (edge functions)" 1 deno test --allow-env supabase/functions
  # Checagem de tipos das Edge Functions: só avisa até o primeiro verde no CI.
  mapfile -t entrypoints < <(ls supabase/functions/*/index.ts 2>/dev/null)
  if ((${#entrypoints[@]})); then
    run_step "deno check (edge functions)" 0 deno check "${entrypoints[@]}"
  fi
else
  skip_step "deno (edge functions)" "deno não instalado"
fi

if [[ "${FLOW_SKIP_DB:-0}" == "1" ]]; then
  skip_step "supabase db reset + pgTAP" "FLOW_SKIP_DB=1"
elif ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
  skip_step "supabase db reset + pgTAP" "Docker indisponível"
else
  SB=(pnpm exec supabase)
  run_step "supabase start (local)" 1 "${SB[@]}" start \
    -x studio,imgproxy,mailpit,edge-runtime,logflare,vector,supavisor
  run_step "supabase db reset (todas as migrations + seed)" 1 "${SB[@]}" db reset --local
  run_step "pgTAP (pnpm db:test)" 1 "${SB[@]}" test db --local
  if [[ "${FLOW_DB_STOP:-0}" == "1" ]]; then
    "${SB[@]}" stop >/dev/null 2>&1 || true
  fi
fi

printf '\n===== Resumo flow-verify =====\n'
printf '%s\n' "${RESULTS[@]}"
printf 'Logs em %s\n' "$LOG_DIR"
exit "$FAILED"
