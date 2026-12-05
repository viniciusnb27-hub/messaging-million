#!/usr/bin/env bash
set -euo pipefail
if [[ "${APP_ENV:-development}" == "production" ]]; then
  echo "Este script não executa diretamente em produção." >&2
  exit 1
fi
pnpm exec supabase --version >/dev/null 2>&1 || { echo "Supabase CLI local ausente." >&2; exit 1; }
mkdir -p validation/backups
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
DUMP="validation/backups/local-${STAMP}.sql"
pnpm exec supabase status >/dev/null
pnpm exec supabase db dump --local -f "$DUMP"
[[ -s "$DUMP" ]] || { echo "Dump vazio." >&2; exit 1; }
SHA="$(sha256sum "$DUMP" | awk '{print $1}')"
cat > "validation/backups/local-${STAMP}.json" <<JSON
{"createdAt":"${STAMP}","dump":"${DUMP}","sha256":"${SHA}","restoreStatus":"PENDING_TEMP_RESTORE"}
JSON
cat > "validation/backup-restore-drill.json" <<JSON
{"createdAt":"${STAMP}","dump":"${DUMP}","sha256":"${SHA}","backupStatus":"PASSED","restoreStatus":"PENDING_TEMP_RESTORE","notes":"O Codex deve restaurar em banco temporário, executar contagens e smoke tests e então alterar restoreStatus para PASSED."}
JSON
echo "Backup local criado: $DUMP"
echo "O Codex deve restaurar este dump em projeto temporário, rodar smoke tests e atualizar o relatório para PASSED."
