#!/usr/bin/env bash
# Fail-closed release runner for the audited PR156 migration catalogue.
#
# It never runs against the repository worktree: `migration fetch`, `list`,
# and `db push` operate only on an mktemp-created reconciliation workspace.
# The audited project ref is seeded only in disposable workspaces. Every
# remote CLI command uses DNS-over-HTTPS and an ephemeral `supabase link` so
# GitHub's IPv4-only runner has the CLI-managed pooler URL without persisting
# it to the checkout.
# A normal push is unavailable unless APPLY_MIGRATIONS is exactly "true"; the
# linked dry-run must name exactly the dynamically computed pending manifest migrations first.  The
# Supabase CLI workdir is explicit on every remote command: a subshell `cd`
# is not a reliable boundary for CLI configuration resolution on runners.
set -euo pipefail
umask 077

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
helper="$repo_root/scripts/eden/prepare-pr156-ephemeral-migration-reconciliation.mjs"
node_bin="${NODE_BIN:-node}"
supabase_bin="${SUPABASE_BIN:-supabase}"
project_ref="${SUPABASE_PROJECT_REF:?SUPABASE_PROJECT_REF is required}"
source_ref="${EVA_PR156_RECONCILE_SOURCE_REF:?EVA_PR156_RECONCILE_SOURCE_REF is required}"
domain_scope="${EVA_PR156_RECONCILE_DOMAIN_SCOPE:-}"
apply_migrations="${APPLY_MIGRATIONS:-false}"
dns_resolver="${EVA_PR156_DNS_RESOLVER:-https}"
receipt_dir="${EVA_PR156_RECONCILE_RECEIPT_DIR:-${RUNNER_TEMP:-${TMPDIR:-/tmp}}/eva-pr156-migration-receipts}"

fail() {
  printf '%s\n' "$1" >&2
  exit 2
}

case "$apply_migrations" in true|false) ;; *) fail "NO_GO_PR156_RECONCILE_APPLY_FLAG_INVALID" ;; esac
case "$dns_resolver" in https|native) ;; *) fail "NO_GO_PR156_RECONCILE_DNS_RESOLVER_INVALID" ;; esac
case "$project_ref" in *[!a-z0-9-]*|'') fail "NO_GO_PR156_RECONCILE_PROJECT_REF_INVALID" ;; esac
[[ "$source_ref" =~ ^[0-9a-f]{40}$ ]] || fail "NO_GO_PR156_RECONCILE_SOURCE_REF_INVALID"
case "$supabase_bin" in *[[:space:]]*|'') fail "NO_GO_PR156_RECONCILE_SUPABASE_BIN_INVALID" ;; esac

command -v "$node_bin" >/dev/null 2>&1 || fail "NO_GO_PR156_RECONCILE_NODE_UNAVAILABLE"
command -v "$supabase_bin" >/dev/null 2>&1 || fail "NO_GO_PR156_RECONCILE_SUPABASE_CLI_UNAVAILABLE"
test -f "$helper" || fail "NO_GO_PR156_RECONCILE_HELPER_MISSING"
[[ -n "${SUPABASE_ACCESS_TOKEN:-}" ]] || fail "NO_GO_PR156_RECONCILE_SUPABASE_TOKEN_REQUIRED"
cli_version="$("$supabase_bin" --version | tr -d '[:space:]')"
[[ "$cli_version" == "2.111.0" ]] || fail "NO_GO_PR156_RECONCILE_SUPABASE_CLI_VERSION:${cli_version:-unknown}"

case "$receipt_dir" in /*) ;; *) fail "NO_GO_PR156_RECONCILE_RECEIPT_DIR_ABSOLUTE_REQUIRED" ;; esac
mkdir -p -m 700 "$receipt_dir"
test -d "$receipt_dir" || fail "NO_GO_PR156_RECONCILE_RECEIPT_DIR_UNAVAILABLE"

tmp_base="${TMPDIR:-/tmp}"
workspace="$(mktemp -d "${tmp_base%/}/eva-pr156-migrations.XXXXXX")"
cleanup() {
  case "$workspace" in "${tmp_base%/}"/eva-pr156-migrations.*) rm -rf "$workspace" ;; *) fail "NO_GO_PR156_RECONCILE_TEMP_WORKSPACE_UNSAFE" ;; esac
}
trap cleanup EXIT

run_helper() {
  EVA_PR156_RECONCILE_SOURCE_REF="$source_ref" \
    EVA_PR156_RECONCILE_DOMAIN_SCOPE="$domain_scope" \
    "$node_bin" "$helper" "$@"
}

seed_disposable_linked_project_ref() {
  local workdir="$1"
  local supabase_dir="$workdir/supabase"
  local temp_dir="$supabase_dir/.temp"
  local ref_file="$temp_dir/project-ref"

  test -d "$supabase_dir" || fail "NO_GO_PR156_RECONCILE_SUPABASE_DIR_MISSING"
  test ! -L "$supabase_dir" || fail "NO_GO_PR156_RECONCILE_SUPABASE_DIR_SYMLINK"
  mkdir -p -m 700 "$temp_dir"
  test -d "$temp_dir" || fail "NO_GO_PR156_RECONCILE_LINK_METADATA_DIR_UNAVAILABLE"
  test ! -L "$temp_dir" || fail "NO_GO_PR156_RECONCILE_LINK_METADATA_DIR_SYMLINK"
  test ! -L "$ref_file" || fail "NO_GO_PR156_RECONCILE_LINK_METADATA_REF_SYMLINK"
  (umask 077; printf '%s\n' "$project_ref" >"$ref_file")
  chmod 600 "$ref_file"
  [[ "$(<"$ref_file")" == "$project_ref" ]] || fail "NO_GO_PR156_RECONCILE_LINK_METADATA_REF_DRIFT"

  SUPABASE_TELEMETRY_DISABLED=1 "$supabase_bin" --dns-resolver "$dns_resolver" --workdir "$workdir" link --project-ref "$project_ref"

  # CLI 2.111 can complete a scoped-token link without materializing a pooler
  # URL.  The disposable project-ref remains the required linkage state.
}

run_remote_supabase() {
  local workdir="$1"
  shift

  case "$workdir" in "$workspace"/*) ;; *) fail "NO_GO_PR156_RECONCILE_REMOTE_WORKDIR_OUT_OF_BOUNDS" ;; esac
  test -d "$workdir" || fail "NO_GO_PR156_RECONCILE_REMOTE_WORKDIR_MISSING"
  test ! -L "$workdir" || fail "NO_GO_PR156_RECONCILE_REMOTE_WORKDIR_SYMLINK"
  "$supabase_bin" --dns-resolver "$dns_resolver" --workdir "$workdir" "$@"
}

cd "$repo_root"
run_helper prepare --workspace "$workspace"
marker_project_ref="$("$node_bin" -e 'const fs=require("fs"); process.stdout.write(JSON.parse(fs.readFileSync(process.argv[1], "utf8")).projectRef)' "$workspace/.eva-pr156-ephemeral-reconciliation.json")"
[[ "$project_ref" == "$marker_project_ref" ]] || fail "NO_GO_PR156_RECONCILE_PROJECT_CATALOG_MISMATCH"

remote_fetch="$workspace/remote-fetch"
reconciled="$workspace/reconciled"
dry_run_output="$receipt_dir/dry-run-output.txt"

seed_disposable_linked_project_ref "$remote_fetch"
(
  run_remote_supabase "$remote_fetch" migration fetch --linked
  run_remote_supabase "$remote_fetch" migration list --linked
) >"$receipt_dir/remote-history-list.txt" 2>&1

run_helper compose --workspace "$workspace"

seed_disposable_linked_project_ref "$reconciled"
(
  run_remote_supabase "$reconciled" migration list --linked
) >"$receipt_dir/reconciled-history-list-before.txt" 2>&1

set +e
run_remote_supabase "$reconciled" db push --linked --dry-run >"$dry_run_output" 2>&1
dry_run_status=$?
set -e
if [[ "$dry_run_status" -ne 0 ]]; then
  printf '%s\n' "NO_GO_PR156_RECONCILE_DRY_RUN_COMMAND_FAILED:status=$dry_run_status" >&2
  tail -n 120 "$dry_run_output" >&2 || true
  exit "$dry_run_status"
fi

run_helper verify-dry-run --workspace "$workspace" --output "$dry_run_output"
cp "$reconciled/DRY-RUN-VERIFIED.json" "$receipt_dir/DRY-RUN-VERIFIED.json"

if [[ "$apply_migrations" == "true" ]]; then
  (
    run_remote_supabase "$reconciled" db push --linked --yes
    run_remote_supabase "$reconciled" migration list --linked
  ) >"$receipt_dir/reconciled-history-list-after.txt" 2>&1
  (
    run_remote_supabase "$reconciled" db push --linked --dry-run
  ) >"$receipt_dir/post-apply-dry-run-output.txt" 2>&1
  run_helper verify-applied --workspace "$workspace" --output "$receipt_dir/post-apply-dry-run-output.txt"
  cp "$reconciled/POST-APPLY-VERIFIED.json" "$receipt_dir/POST-APPLY-VERIFIED.json"
  printf '%s\n' "PR156_LINKED_MIGRATIONS_APPLIED_AFTER_EXACT_DRY_RUN"
  printf '%s\n' "DB_PUSH_EXECUTED=true"
else
  printf '%s\n' "PR156_LINKED_DRY_RUN_ONLY"
  printf '%s\n' "DB_PUSH_EXECUTED=false"
fi

printf '%s\n' "PR156_RECONCILIATION_RECEIPTS=$receipt_dir"
printf '%s\n' "REMOTE_MUTATION=$([[ "$apply_migrations" == true ]] && printf true || printf false)"
