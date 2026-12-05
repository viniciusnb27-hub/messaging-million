#!/usr/bin/env bash
# Instala o cron do e2e noturno na VPS (3h da manhã). Rodar uma vez, por quem tem acesso,
# DEPOIS de conferir uptime/free e que não há CI pesado no mesmo horário. Usa só um clone
# de teste (EVA_E2E_DIR), nunca /opt/evadisparador.
set -euo pipefail
dir="${EVA_E2E_DIR:?Defina EVA_E2E_DIR (clone de teste do repositório)}"
saida="${EVA_E2E_SAIDA:-/var/log/eva-e2e-noturno}"
linha="0 3 * * * cd ${dir} && git pull -q --ff-only && bun install --frozen-lockfile && node scripts/qualidade/e2e-noturno.mjs --saida ${saida} >> ${saida}/cron.log 2>&1"
mkdir -p "$saida"
( crontab -l 2>/dev/null | grep -v 'e2e-noturno.mjs' || true; echo "$linha" ) | crontab -
echo "Agendado: $linha"
