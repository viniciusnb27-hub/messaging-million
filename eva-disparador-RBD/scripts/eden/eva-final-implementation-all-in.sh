#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-check}"
ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$ROOT"

AUTHORITY="docs/eden/EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818.md"
MACHINE_AUTHORITY="docs/eden/specs/eva-final-business-operating-system-20260818.yaml"
DETAIL_MANIFEST="docs/eden/specs/eva-final-implementation-all-in-20260818.yaml"
BUSINESS_OS_OVERLAY="docs/eden/specs/eva-final-business-operating-system-overlay-20260818.yaml"
BUSINESS_RULES="docs/eden/specs/eva-final-business-rules-20260818.yaml"
STRATEGY_CONTRACT="docs/eden/EDEN-EVA-STRATEGY-PORTFOLIO-GROWTH-CONTRACTS-20260818.md"
STRATEGY_MANIFEST="docs/eden/specs/eva-strategy-portfolio-growth-contracts-20260818.yaml"
DEEP_AUDIT="docs/eden/EDEN-EVA-DEEP-BUSINESS-OPERATING-SYSTEM-AUDIT-20260818.md"
FINANCE_FINAL="docs/eden/EDEN-EVA-FINANCE-CONTROL-MODEL-FINAL-20260818.md"
SECURITY_FINAL="docs/eden/EDEN-EVA-SECURITY-AND-TRUST-FINAL-20260818.md"
PROD_CACHE="docs/eden/EDEN-EVA-PRODUCTION-EXECUTION-CACHE-20260818.md"
LAUNCH_PACK="docs/eden/EDEN-EVA-FINAL-EXECUTION-LAUNCH-PACK-20260818.md"
FUNCTIONAL_UI="docs/eden/EDEN-EVA-FUNCTIONAL-CLEVEL-CONTROL-SURFACES-20260818.md"
FUNCTIONAL_UI_MANIFEST="docs/eden/specs/eva-functional-control-surfaces-20260818.yaml"
COVERAGE="docs/eden/EDEN-EVA-FINAL-SUPER-IMPLEMENTATION-COVERAGE-20260818.md"
INTEGRATIONS="docs/eden/EDEN-EVA-INTEGRATIONS-CONTROL-CENTER-20260817.md"
NOTION="docs/eden/EDEN-EVA-NOTION-MCP-GOVERNED-IN-SCOPE-20260817.md"
STALE="docs/eden/EDEN-STALE-PR-RECONCILIATION-20260817.md"
CARDAPIO="docs/eden/EDEN-CARDAPIO-SUBDOMAIN-SSO-PREBUILD-20260817.md"
BACKLOG="docs/eden/specs/eva-implementation-backlog.json"

required=(
  "AGENTS.md"
  "$AUTHORITY"
  "$MACHINE_AUTHORITY"
  "$DETAIL_MANIFEST"
  "$BUSINESS_OS_OVERLAY"
  "$BUSINESS_RULES"
  "$STRATEGY_CONTRACT"
  "$STRATEGY_MANIFEST"
  "$DEEP_AUDIT"
  "$FINANCE_FINAL"
  "$SECURITY_FINAL"
  "$PROD_CACHE"
  "$LAUNCH_PACK"
  "$FUNCTIONAL_UI"
  "$FUNCTIONAL_UI_MANIFEST"
  "$COVERAGE"
  "$INTEGRATIONS"
  "$NOTION"
  "$STALE"
  "$CARDAPIO"
  "$BACKLOG"
  "docs/eva-production-source-of-truth.md"
  "docs/production-release-runbook.md"
  "docs/codex/eva-v11-production-snapshot.md"
  "docs/codex/sql-candidates/v11_preflight_schema_contract.sql"
  "docs/eden/prebuild/future-runtime/001_future_runtime_foundation.sql"
  "docs/eden/prebuild/future-runtime/002_future_runtime_hardening.sql"
  "docs/eden/prebuild/future-runtime/contracts.ts"
  "docs/eden/prebuild/future-runtime/runtime-services-prebuild.ts"
  "docs/eden/prebuild/future-runtime/privacy-lineage-prebuild.ts"
  "docs/eden/prebuild/future-runtime/race-load-prebuild.ts"
  "docs/eden/prebuild/future-runtime/operational-rules-prebuild.ts"
  "docs/eden/prebuild/future-runtime/incident-restore-purge-prebuild.sh"
  "docs/eden/prebuild/multiproduct/product-contracts.ts"
  "docs/eden/prebuild/multiproduct/product-sso-handoff-index.ts"
  "docs/eden/prebuild/multiproduct/payment-intent-fake.ts"
  "docs/eden/prebuild/mcp/MCP-CONTROL-PLANE-MANIFEST.yaml"
  "docs/eden/prebuild/mcp/full-control-plane-prebuild.ts"
  "docs/eden/prebuild/mcp/full-control-plane-prebuild.test.ts"
  "scripts/deploy-production-vps.sh"
  "scripts/verify-production-vps.sh"
  ".github/workflows/deploy-production.yml"
)

for file in "${required[@]}"; do
  [[ -f "$file" ]] || { echo "NO_GO_FINAL_MISSING:$file"; exit 2; }
done

# Sole authority and completion target.
grep -q "status: SOLE_FINAL_EXECUTION_AUTHORITY" "$AUTHORITY" || { echo "NO_GO_FINAL_HUMAN_AUTHORITY"; exit 3; }
grep -q "EVA_FINAL_BUSINESS_OPERATING_SYSTEM_READY_FOR_REAL_TESTS" "$AUTHORITY" || { echo "NO_GO_FINAL_BUSINESS_OS_STATE"; exit 4; }
grep -q "status: SOLE_FINAL_MACHINE_EXECUTION_AUTHORITY" "$MACHINE_AUTHORITY" || { echo "NO_GO_FINAL_MACHINE_AUTHORITY"; exit 5; }
grep -q "EVA_FINAL_BUSINESS_OPERATING_SYSTEM_READY_FOR_REAL_TESTS" "$MACHINE_AUTHORITY" || { echo "NO_GO_FINAL_MACHINE_STATE"; exit 6; }
grep -q "remaining_internal_functional_backlog_target: 0" "$DETAIL_MANIFEST" || { echo "NO_GO_FINAL_BACKLOG_TARGET"; exit 7; }
grep -q "remaining_missing_recovered_capabilities_target: 0" "$DETAIL_MANIFEST" || { echo "NO_GO_FINAL_RECOVERED_SCOPE_TARGET"; exit 8; }
grep -q "remaining_direct_sensitive_browser_writes_target: 0" "$DETAIL_MANIFEST" || { echo "NO_GO_FINAL_BROWSER_WRITE_TARGET"; exit 9; }

# Core business operating system foundations.
grep -q "one_context_engine" "$DETAIL_MANIFEST" || { echo "NO_GO_FINAL_CONTEXT_ENGINE"; exit 10; }
grep -q "one_command_bus" "$DETAIL_MANIFEST" || { echo "NO_GO_FINAL_COMMAND_BUS"; exit 11; }
grep -q "one_event_ledger" "$DETAIL_MANIFEST" || { echo "NO_GO_FINAL_EVENT_LEDGER"; exit 12; }
grep -q "customer_360" "$BUSINESS_OS_OVERLAY" || { echo "NO_GO_FINAL_CUSTOMER360"; exit 13; }
grep -q "workflow_studio" "$BUSINESS_OS_OVERLAY" || { echo "NO_GO_FINAL_WORKFLOW_STUDIO"; exit 14; }
grep -q "agent_factory" "$BUSINESS_OS_OVERLAY" || { echo "NO_GO_FINAL_AGENT_FACTORY"; exit 15; }
grep -q "customer_success_support_billing_upsell" "$BUSINESS_OS_OVERLAY" || { echo "NO_GO_FINAL_POST_SALE"; exit 16; }
grep -q "universal_search_command_palette" "$BUSINESS_OS_OVERLAY" || { echo "NO_GO_FINAL_SEARCH_COMMAND_PALETTE"; exit 17; }
grep -q "notification_action_center" "$BUSINESS_OS_OVERLAY" || { echo "NO_GO_FINAL_ACTION_CENTER"; exit 18; }
grep -q "data_quality_entity_resolution" "$BUSINESS_OS_OVERLAY" || { echo "NO_GO_FINAL_DATA_QUALITY"; exit 19; }
grep -q "feature_effect_switchboard" "$BUSINESS_OS_OVERLAY" || { echo "NO_GO_FINAL_ROLLOUT_SWITCHBOARD"; exit 20; }

# Strategy, portfolio, acquisition and contracts.
grep -q "/gestao/estrategia" "$STRATEGY_CONTRACT" || { echo "NO_GO_FINAL_STRATEGY_WORKSPACE"; exit 21; }
grep -q "/trabalho/projetos" "$STRATEGY_CONTRACT" || { echo "NO_GO_FINAL_PORTFOLIO_WORKSPACE"; exit 22; }
grep -q "/crm/aquisicao" "$STRATEGY_CONTRACT" || { echo "NO_GO_FINAL_ACQUISITION_WORKSPACE"; exit 23; }
grep -q "/governanca/contratos" "$STRATEGY_CONTRACT" || { echo "NO_GO_FINAL_CONTRACTS_WORKSPACE"; exit 24; }
grep -q "remaining_strategy_execution_gap_target: 0" "$STRATEGY_MANIFEST" || { echo "NO_GO_FINAL_STRATEGY_TARGET"; exit 25; }
grep -q "remaining_acquisition_governance_gap_target: 0" "$STRATEGY_MANIFEST" || { echo "NO_GO_FINAL_ACQUISITION_TARGET"; exit 26; }
grep -q "remaining_contract_obligation_gap_target: 0" "$STRATEGY_MANIFEST" || { echo "NO_GO_FINAL_CONTRACT_TARGET"; exit 27; }

# Canonical business rules and MCP targets.
grep -q "mcp:" "$BUSINESS_RULES" || { echo "NO_GO_FINAL_RULES_MCP"; exit 28; }
grep -q "internal: LIVE_HEALTHY_TARGET" "$BUSINESS_RULES" || { echo "NO_GO_FINAL_MCP_INTERNAL_TARGET"; exit 29; }
grep -q "notion: LIVE_GOVERNED_TARGET" "$BUSINESS_RULES" || { echo "NO_GO_FINAL_MCP_NOTION_TARGET"; exit 30; }
grep -q "chatgpt: LIVE_GOVERNED_TARGET" "$BUSINESS_RULES" || { echo "NO_GO_FINAL_MCP_CHATGPT_TARGET"; exit 31; }
grep -q "codex: LIVE_GOVERNED_TARGET" "$BUSINESS_RULES" || { echo "NO_GO_FINAL_MCP_CODEX_TARGET"; exit 32; }
grep -q "nutrition:" "$BUSINESS_RULES" || { echo "NO_GO_FINAL_MOBI_NUTRITION_RULE"; exit 33; }
grep -q "price_status: UNAVAILABLE_UNTIL_APPROVED_SOURCE" "$BUSINESS_RULES" || { echo "NO_GO_FINAL_NUTRITION_FAIL_CLOSED"; exit 34; }
grep -q "return_30_days" "$BUSINESS_RULES" || { echo "NO_GO_FINAL_RETURN_RULE"; exit 35; }

# Finance completeness.
grep -q "Procure-to-Pay" "$FINANCE_FINAL" || { echo "NO_GO_FINAL_PROCURE_TO_PAY"; exit 36; }
grep -q "Fechamento mensal" "$FINANCE_FINAL" || { echo "NO_GO_FINAL_MONTH_CLOSE"; exit 37; }
grep -q "Intercompany" "$FINANCE_FINAL" || { echo "NO_GO_FINAL_INTERCOMPANY"; exit 38; }
grep -q "/financeiro/fechamento" "$FINANCE_FINAL" || { echo "NO_GO_FINAL_CLOSE_ROUTE"; exit 39; }
grep -q "/financeiro/contabilidade" "$FINANCE_FINAL" || { echo "NO_GO_FINAL_ACCOUNTING_ROUTE"; exit 40; }
grep -q "PENDING_BUSINESS_DEFINITION" "$FINANCE_FINAL" || { echo "NO_GO_FINAL_PENDING_FINANCE_FAIL_CLOSED"; exit 41; }

# Security completeness.
grep -q "SECURITY DEFINER" "$SECURITY_FINAL" || { echo "NO_GO_FINAL_SECURITY_DEFINER"; exit 42; }
grep -q "query string" "$SECURITY_FINAL" || { echo "NO_GO_FINAL_QUERY_SECRET_RULE"; exit 43; }
grep -q "/governanca/seguranca" "$SECURITY_FINAL" || { echo "NO_GO_FINAL_SECURITY_CENTER"; exit 44; }
grep -q "C-Level não bypassa" "$SECURITY_FINAL" || { echo "NO_GO_FINAL_CLEVEL_NO_BYPASS"; exit 45; }

# Canonical safety invariants.
grep -q "preserve_supabase_auth: true" "$DETAIL_MANIFEST" || { echo "NO_GO_FINAL_AUTH"; exit 46; }
grep -q "second_ledger: false" "$DETAIL_MANIFEST" || { echo "NO_GO_FINAL_LEDGER"; exit 47; }
grep -q "second_crm: false" "$DETAIL_MANIFEST" || { echo "NO_GO_FINAL_CRM"; exit 48; }
grep -q "second_policy_engine: false" "$DETAIL_MANIFEST" || { echo "NO_GO_FINAL_POLICY"; exit 49; }
grep -q "second_dispatch_authority: false" "$DETAIL_MANIFEST" || { echo "NO_GO_FINAL_DISPATCH"; exit 50; }
grep -q "second_mcp_control_plane: false" "$DETAIL_MANIFEST" || { echo "NO_GO_FINAL_MCP"; exit 51; }
grep -q "browser_sensitive_domain_direct_write: false" "$DETAIL_MANIFEST" || { echo "NO_GO_FINAL_BROWSER_DOMAIN_WRITE"; exit 52; }
grep -q "c_level_bypass: false" "$DETAIL_MANIFEST" || { echo "NO_GO_FINAL_CLEVEL_BYPASS"; exit 53; }

# Functional UI contract: no generic/read-only final control surfaces.
grep -q "AutoModuleV11Page.*não é destino final" "$FUNCTIONAL_UI" || { echo "NO_GO_FINAL_AUTO_MODULE_RULE"; exit 54; }
grep -q "admin.integrations.*substituir readiness read-only" "$FUNCTIONAL_UI" || { echo "NO_GO_FINAL_INTEGRATIONS_FUNCTIONAL_RULE"; exit 55; }
grep -q "management.hr.*substituir AutoModule" "$FUNCTIONAL_UI" || { echo "NO_GO_FINAL_HR_FUNCTIONAL_RULE"; exit 56; }
grep -q "management.franchises.*substituir AutoModule" "$FUNCTIONAL_UI" || { echo "NO_GO_FINAL_FRANCHISE_FUNCTIONAL_RULE"; exit 57; }
grep -q "franchise.bi.*substituir AutoModule" "$FUNCTIONAL_UI" || { echo "NO_GO_FINAL_BI_FUNCTIONAL_RULE"; exit 58; }
grep -q "legal.tenders.*substituir AutoModule" "$FUNCTIONAL_UI" || { echo "NO_GO_FINAL_TENDERS_FUNCTIONAL_RULE"; exit 59; }
grep -q "Academy sidebar.*remover handoff externo" "$FUNCTIONAL_UI" || { echo "NO_GO_FINAL_ACADEMY_INTERNAL_UI_RULE"; exit 60; }
grep -q "business_controls_must_move_to_domains: true" "$FUNCTIONAL_UI_MANIFEST" || { echo "NO_GO_FINAL_SETTINGS_DOMAIN_RULE"; exit 61; }

# Production facts must remain cached.
grep -q "https://crm.yattatecnologia.com/readyz" "$PROD_CACHE" || { echo "NO_GO_FINAL_READYZ_CACHE"; exit 62; }
grep -q "/opt/evadisparador/release-source" "$PROD_CACHE" || { echo "NO_GO_FINAL_RELEASE_SOURCE_CACHE"; exit 63; }
grep -q "crm_leads" "$PROD_CACHE" || { echo "NO_GO_FINAL_CRM_AUTHORITY_CACHE"; exit 64; }
grep -q "eva_finance_contracts" "$PROD_CACHE" || { echo "NO_GO_FINAL_FINANCE_AUTHORITY_CACHE"; exit 65; }
grep -q "PR #146" "$PROD_CACHE" || { echo "NO_GO_FINAL_REHEARSAL_HARVEST_RULE"; exit 66; }

# Launch pack must prohibit rediscovery / stale global merge and require recovered scope.
grep -q "Nenhuma Luna repete" "$LAUNCH_PACK" || { echo "NO_GO_FINAL_LANE_REDISCOVERY_RULE"; exit 67; }
grep -q "merge/rebase global: \*\*PROIBIDO\*\*" "$LAUNCH_PACK" || { echo "NO_GO_FINAL_STALE_MERGE_RULE"; exit 68; }
grep -q "Capacidades recuperadas" "$LAUNCH_PACK" || { echo "NO_GO_FINAL_RECOVERED_SCOPE_LAUNCH"; exit 69; }

# Prebuild integrity checks. These do not promote runtime.
if [[ -x docs/eden/prebuild/future-runtime/apply/check-future-runtime-prebuild.sh ]]; then
  docs/eden/prebuild/future-runtime/apply/check-future-runtime-prebuild.sh >/tmp/eva-final-future-runtime.log 2>&1 || {
    cat /tmp/eva-final-future-runtime.log
    echo "NO_GO_FINAL_FUTURE_RUNTIME_CHECK"
    exit 70
  }
fi
if [[ -x docs/eden/prebuild/multiproduct/apply/apply-multiproduct-prebuild.sh ]]; then
  docs/eden/prebuild/multiproduct/apply/apply-multiproduct-prebuild.sh check >/tmp/eva-final-multiproduct.log 2>&1 || {
    cat /tmp/eva-final-multiproduct.log
    echo "NO_GO_FINAL_MULTIPRODUCT_CHECK"
    exit 71
  }
fi
if [[ -x docs/eden/prebuild/mcp/apply/apply-mcp-ui-prebuild.sh ]]; then
  docs/eden/prebuild/mcp/apply/apply-mcp-ui-prebuild.sh check >/tmp/eva-final-mcp.log 2>&1 || {
    cat /tmp/eva-final-mcp.log
    echo "NO_GO_FINAL_MCP_CHECK"
    exit 72
  }
fi

if [[ "$MODE" == "check" ]]; then
  echo "EVA_FINAL_BUSINESS_OPERATING_SYSTEM_CHECK_PASS"
  echo "AUTHORITY:$AUTHORITY"
  echo "MACHINE_AUTHORITY:$MACHINE_AUTHORITY"
  echo "DETAIL_MANIFEST:$DETAIL_MANIFEST"
  echo "BUSINESS_OS_OVERLAY:$BUSINESS_OS_OVERLAY"
  echo "BUSINESS_RULES:$BUSINESS_RULES"
  echo "STRATEGY_CONTRACT:$STRATEGY_CONTRACT"
  echo "STRATEGY_MANIFEST:$STRATEGY_MANIFEST"
  echo "FINANCE_FINAL:$FINANCE_FINAL"
  echo "SECURITY_FINAL:$SECURITY_FINAL"
  echo "PRODUCTION_CACHE:$PROD_CACHE"
  echo "LAUNCH_PACK:$LAUNCH_PACK"
  echo "NEXT: capture volatile production once, then execute the unified delta."
  exit 0
fi

if [[ "$MODE" == "launch" ]]; then
  [[ "${EVA_FINAL_PRODUCTION_CAPTURED:-0}" == "1" ]] || {
    echo "NO_GO_FINAL_PRODUCTION_STATE_NOT_CAPTURED"
    echo "Capture /readyz, VPS active web/scheduler, Supabase inventory, flags and security posture once."
    exit 80
  }
  [[ "${EVA_FINAL_AUTHORITIES_RECONCILED:-0}" == "1" ]] || {
    echo "NO_GO_FINAL_AUTHORITIES_NOT_RECONCILED"
    echo "Resolve migration timestamps, RLS/grants/helpers, Context/Command/Event, routes and single authorities."
    exit 81
  }
  cat <<'EOF'
EVA_FINAL_BUSINESS_OPERATING_SYSTEM_LAUNCH_READY
Use EDEN-EVA-FINAL-BUSINESS-OPERATING-SYSTEM-20260818 and eva-final-business-operating-system-20260818.yaml as sole authorities.
Use mandatory component manifests/contracts as a union; never drop scope for speed.
Capture volatile production once, distribute one fact pack, then work by delta.
Harvest stale branches selectively; never merge them globally.
Promote all internal backlog and recovered capabilities, including strategy/projects, acquisition and contracts, in one execution.
No control domain may remain generic/read-only and no sensitive mutation may remain a direct browser table write.
External credentials, providers, numbers, DNS, money and explicit GO remain gates, not internal software backlog.
EOF
  exit 0
fi

echo "usage: $0 check|launch"
exit 64
