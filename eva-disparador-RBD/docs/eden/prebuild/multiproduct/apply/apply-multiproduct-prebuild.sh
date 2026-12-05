#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-check}"
ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT"

PRE="docs/eden/prebuild/multiproduct"
STAMP="${EVA_MP_MIGRATION_STAMP:-20260818000100}"
MIGRATION="supabase/migrations/${STAMP}_eva_multiproduct_foundation.sql"
RPC_MIGRATION="supabase/migrations/${STAMP%??}01_eva_multiproduct_rpcs.sql"

fail(){ printf 'NO_GO_PREBUILD: %s\n' "$*" >&2; exit 1; }

[[ -f AGENTS.md ]] || fail "not in eva-disparador root"

# Required prebuild artifacts.
for f in \
  "$PRE/001_eva_multiproduct_foundation.sql" \
  "$PRE/002_product_rpcs.sql" \
  "$PRE/product-contracts.ts" \
  "$PRE/payment-intent-fake.ts" \
  "$PRE/product-sso-handoff-index.ts" \
  "$PRE/ui/ProductsPage.tsx" \
  "$PRE/ui/useAvailableProducts.ts" \
  "$PRE/ui/ProductLaunchButton.tsx" \
  "$PRE/tests/product-sso-handoff.test.ts" \
  "$PRE/tests/products-page.spec.ts" \
  "$PRE/multiproduct-negative-tests.sql" \
  "$PRE/apply/ui-current-baseline.patch"; do
  [[ -f "$f" ]] || fail "missing $f"
done

# The canonical V11 operating-domain route already owns /produtos on this
# branch. The legacy prebuild patch would add a duplicate route, so it is
# intentionally retained as historical planning material rather than applied.
if grep -A 2 'moduleKey: "products"' src/lib/eva/v11/planned-routes.tsx | grep -q 'path: "/produtos"'; then
  if [[ "$MODE" == "check" ]]; then
    echo "PREBUILD_CHECK_PASS"
    echo "ALREADY_MATERIALIZED: canonical V11 /produtos route owns the product workspace."
    echo "No runtime files were changed."
    exit 0
  fi
  fail "products workspace is already materialized; refusing duplicate legacy apply"
fi

# Baseline lock: the legacy fast path is allowed only for its audited snapshot.
[[ "$(git rev-parse HEAD:src/App.tsx)" == "2fb481e96cab3389db2f7f0dae2b4612eea38bc8" ]] || fail "src/App.tsx drifted"
[[ "$(git rev-parse HEAD:src/components/eva/nav.ts)" == "278b3859c3719124503b6a172ab468eeae65aa1c" ]] || fail "nav.ts drifted"
[[ "$(git rev-parse HEAD:src/components/AppSidebar.tsx)" == "d7282d0113b886b80b492dbdb049d771ab04630e" ]] || fail "AppSidebar.tsx drifted"

# Hard stop on unresolved assumptions. Codex may replace these checks with current canonical helpers.
grep -q "public.memberships" "$PRE/002_product_rpcs.sql" || fail "membership assumption missing"

git apply --check "$PRE/apply/ui-current-baseline.patch" || fail "UI patch no longer applies cleanly"

if [[ "$MODE" == "check" ]]; then
  cat <<'EOF'
PREBUILD_CHECK_PASS
Fast path is structurally applicable to the locked UI baseline.
Next: reconcile SQL authority names/helpers, then run with APPLY=1 or argument apply.
No runtime files were changed.
EOF
  exit 0
fi

[[ "$MODE" == "apply" ]] || fail "usage: apply-multiproduct-prebuild.sh [check|apply]"
[[ "${EVA_MP_RECONCILED:-0}" == "1" ]] || fail "set EVA_MP_RECONCILED=1 only after SQL/auth reconciliation"

mkdir -p src/features/products/ui src/lib/eva/products supabase/functions/product-sso-handoff

cp "$PRE/product-contracts.ts" src/features/products/product-contracts.ts
cp "$PRE/ui/ProductsPage.tsx" src/features/products/ui/ProductsPage.tsx
cp "$PRE/ui/useAvailableProducts.ts" src/features/products/ui/useAvailableProducts.ts
cp "$PRE/ui/ProductLaunchButton.tsx" src/features/products/ui/ProductLaunchButton.tsx
cp "$PRE/payment-intent-fake.ts" src/lib/eva/products/payment-intent-fake.ts
cp "$PRE/product-sso-handoff-index.ts" supabase/functions/product-sso-handoff/index.ts
cp "$PRE/tests/product-sso-handoff.test.ts" supabase/functions/product-sso-handoff/index.test.ts
cp "$PRE/tests/products-page.spec.ts" tests/e2e/multiproduct-products.spec.ts
cp "$PRE/multiproduct-negative-tests.sql" supabase/tests/database/eva_multiproduct_negative.pgtap.sql
cp "$PRE/001_eva_multiproduct_foundation.sql" "$MIGRATION"
cp "$PRE/002_product_rpcs.sql" "$RPC_MIGRATION"

git apply "$PRE/apply/ui-current-baseline.patch"

cat <<EOF
PREBUILD_APPLIED
migration=$MIGRATION
rpc_migration=$RPC_MIGRATION
provider_enabled=false
external_effects=false
Next mandatory commands:
  git diff --check
  bun run typecheck
  bun run lint
  node scripts/validate-edge-functions.mjs
  deno check supabase/functions/product-sso-handoff/index.ts
  supabase db reset --local --no-seed
  supabase test db --local supabase/tests/database
EOF
