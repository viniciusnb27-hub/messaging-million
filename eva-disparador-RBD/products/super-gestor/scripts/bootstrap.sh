#!/usr/bin/env bash
set -euo pipefail
corepack enable
pnpm install
if [[ ! -f .env.local ]]; then
  cp .env.example .env.local
fi
pnpm repo:check
echo "Starter preparado. Execute: pnpm dev"
