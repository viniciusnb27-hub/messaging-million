#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NAME="yatta-super-gestor-codex-ready"
OUT="${1:-$ROOT/../${NAME}.zip}"
cd "$ROOT"

node scripts/product-factory-validate.mjs
node scripts/run-golden-tests.mjs
node scripts/static-validation.mjs
node scripts/security-check.mjs
node scripts/sql-static-check.mjs
node scripts/ts-syntax-check.mjs
node scripts/verify-repo.mjs
node scripts/platform-verify.mjs
node scripts/generate-sbom.mjs
node scripts/write-full-validation-report.mjs
node scripts/generate-release-manifest.mjs

rm -f "$OUT" "${OUT}.sha256"
zip -qr "$OUT" . \
  -x "node_modules/*" ".git/*" "dist/*" ".output/*" "coverage/*" ".generated/eva-design-source/*" "validation/backups/*" "validation-logs/*" ".env" ".env.local" "*.zip"
sha256sum "$OUT" > "${OUT}.sha256"
unzip -tq "$OUT" >/dev/null
printf '%s\n' "$OUT"
