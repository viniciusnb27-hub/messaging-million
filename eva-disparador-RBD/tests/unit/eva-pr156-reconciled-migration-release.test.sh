#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
runner="$root/scripts/eden/run-pr156-reconciled-migration-release.sh"
node_bin="${NODE_BIN:-node}"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/eva-pr156-release-runner-test.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

mock="$tmp/supabase"
log="$tmp/supabase.log"
export TEST_SUPABASE_LOG="$log"
export TEST_ROOT="$root"
export TEST_PROJECT_REF="cuzhggjtfamlhdvbzafj"

cat >"$mock" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail

workdir=""
while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --dns-resolver)
      test "${2:-}" = "${TEST_DNS_RESOLVER:-https}"
      printf 'DNS_RESOLVER=%s\n' "${2:-}" >>"$TEST_SUPABASE_LOG"
      shift 2
      ;;
    --workdir)
      workdir="${2:-}"
      test -n "$workdir"
      test -d "$workdir"
      test ! -L "$workdir"
      printf 'WORKDIR=%s\n' "$workdir" >>"$TEST_SUPABASE_LOG"
      shift 2
      ;;
    *) break ;;
  esac
done

assert_disposable_link_metadata() {
  test -n "$workdir"
  ref_file="$workdir/supabase/.temp/project-ref"
  test -f "$ref_file"
  test ! -L "$ref_file"
  test "$(cat "$ref_file")" = "$TEST_PROJECT_REF"
  mode="$(stat -c %a "$ref_file" 2>/dev/null || stat -f %Lp "$ref_file")"
  test "$mode" = "600"
  printf 'PWD=%s WORKDIR=%s REF=%s CMD=%s\n' "$PWD" "$workdir" "$(cat "$ref_file")" "$*" >>"$TEST_SUPABASE_LOG"
}

case "$1:${2:-}" in
  --version:)
    printf 'PWD=%s CMD=%s\n' "$PWD" "$*" >>"$TEST_SUPABASE_LOG"
    printf '2.111.0\n'
    ;;
  link:--project-ref)
    assert_disposable_link_metadata "$1"
    test "${3:-}" = "$TEST_PROJECT_REF"
    test -z "${SUPABASE_DB_PASSWORD:-}"
    printf 'LINK_EPHEMERAL=true\n' >>"$TEST_SUPABASE_LOG"
    printf 'mock linked disposable project metadata\n'
    ;;
  migration:list)
    assert_disposable_link_metadata
    printf 'mock %s\n' "$*"
    ;;
  migration:fetch)
    assert_disposable_link_metadata
    node - "$workdir/.." <<'NODE'
const fs = require("fs");
const path = require("path");
const workspace = process.argv[2];
const marker = JSON.parse(fs.readFileSync(path.join(workspace, ".eva-pr156-ephemeral-reconciliation.json"), "utf8"));
const audited = JSON.parse(fs.readFileSync(path.join(process.env.TEST_ROOT, "docs/eden/evidence/PR156-REMOTE-15-STATEMENTS-AUDITED-EXPORT-20260820.json"), "utf8"));
const migrations = path.join(workspace, "remote-fetch", "supabase", "migrations");
for (const version of marker.expectedRemoteVersions) {
  const historical = marker.expectedHistorical15.find((entry) => entry.version === version);
  const suffix = historical ? historical.name : `remote_history_${version}`;
  const statements = historical
    ? audited.rows.find((entry) => entry.version === version).statements
    : [`-- remote ${version}\nselect 1;`];
  fs.writeFileSync(path.join(migrations, `${version}_${suffix}.sql`), `${statements.join(";\n")};\n`);
}
NODE
    printf 'mock fetched audited remote history\n'
    ;;
  db:push)
    assert_disposable_link_metadata
    if [[ "$*" == 'db push --linked --dry-run' ]]; then
      printf 'DB_DRY_RUN=true\n' >>"$TEST_SUPABASE_LOG"
      if [[ -f "$workdir/.applied" ]]; then
        printf 'Remote database is up to date.\n'
      else
        node - "$workdir/.." <<'NODE'
const fs = require("fs");
const path = require("path");
const manifest = JSON.parse(fs.readFileSync(path.join(process.argv[2], "reconciled", "COMPOSED-MANIFEST.json"), "utf8"));
for (const version of manifest.pendingCandidateVersions) console.log(`Would apply migration ${version}`);
NODE
      fi
    elif [[ "$*" == 'db push --linked --yes' ]]; then
      printf 'DB_PUSH_APPLY=true\n' >>"$TEST_SUPABASE_LOG"
      : >"$workdir/.applied"
      printf 'mock applied only reviewed migrations\n'
    else
      printf 'unexpected db push form: %s\n' "$*" >&2
      exit 33
    fi
    ;;
  *)
    printf 'unexpected command: %s\n' "$*" >&2
    exit 34
    ;;
esac
MOCK
chmod 700 "$mock"

grep -F 'seed_disposable_linked_project_ref' "$runner" >/dev/null
grep -F '"$supabase_bin" --dns-resolver "$dns_resolver" --workdir "$workdir" "$@"' "$runner" >/dev/null
! grep -F 'SUPABASE_DB_PASSWORD' "$runner"
grep -F 'SUPABASE_TELEMETRY_DISABLED=1 "$supabase_bin" --dns-resolver "$dns_resolver" --workdir "$workdir" link --project-ref "$project_ref"' "$runner" >/dev/null

run_case() {
  local mode="$1"
  local receipt="$tmp/receipts-$mode"
  : >"$log"
  set +e
  SUPABASE_BIN="$mock" \
    SUPABASE_ACCESS_TOKEN="test-only-token" \
    SUPABASE_PROJECT_REF="cuzhggjtfamlhdvbzafj" \
    EVA_PR156_RECONCILE_SOURCE_REF="$(git -C "$root" rev-parse HEAD)" \
    EVA_PR156_RECONCILE_RECEIPT_DIR="$receipt" \
    APPLY_MIGRATIONS="$mode" \
    NODE_BIN="$node_bin" \
    bash "$runner" >"$tmp/$mode.stdout" 2>"$tmp/$mode.stderr"
  runner_status=$?
  set -e
  if [[ "$runner_status" -ne 0 ]]; then
    printf 'PR156 runner failed in mode=%s status=%s\n' "$mode" "$runner_status" >&2
    printf '%s\n' '--- runner stdout ---' >&2
    cat "$tmp/$mode.stdout" >&2 || true
    printf '%s\n' '--- runner stderr ---' >&2
    cat "$tmp/$mode.stderr" >&2 || true
    printf '%s\n' '--- supabase mock log ---' >&2
    cat "$log" >&2 || true
    return "$runner_status"
  fi
  test -f "$receipt/DRY-RUN-VERIFIED.json"
  "$node_bin" -e 'const receipt=require(process.argv[1]); if(!Array.isArray(receipt.pendingVersions)||receipt.pendingPr156CandidateCount<1||receipt.pendingPr156CandidateCount!==receipt.pendingVersions.length) process.exit(1)' "$receipt/DRY-RUN-VERIFIED.json"
  test "$(grep -c '^PWD=' "$log")" -ge 7
  test "$(grep -F "PWD=$root WORKDIR=" "$log" | wc -l | tr -d ' ')" -ge 6
  test "$(grep -c '^WORKDIR=' "$log")" -ge 6
  ! grep -F "WORKDIR=$root" "$log"
  test "$(grep -F "DNS_RESOLVER=${TEST_DNS_RESOLVER:-https}" "$log" | wc -l | tr -d ' ')" -ge 4
  test "$(grep -F "REF=$TEST_PROJECT_REF" "$log" | wc -l | tr -d ' ')" -ge 4
  test "$(grep -F 'LINK_EPHEMERAL=true' "$log" | wc -l | tr -d ' ')" = "2"
  test "$(grep -F 'CMD=link' "$log" | wc -l | tr -d ' ')" = "2"
  ! grep -F 'CMD=link' "$log" | grep -F "WORKDIR=$root"
  grep -F 'DB_DRY_RUN=true' "$log" >/dev/null
}

run_case false
grep -F 'PR156_LINKED_DRY_RUN_ONLY' "$tmp/false.stdout" >/dev/null
! grep -F 'DB_PUSH_APPLY=true' "$log"

run_case true
grep -F 'PR156_LINKED_MIGRATIONS_APPLIED_AFTER_EXACT_DRY_RUN' "$tmp/true.stdout" >/dev/null
test "$(grep -F 'DB_PUSH_APPLY=true' "$log" | wc -l | tr -d ' ')" = "1"
test -f "$tmp/receipts-true/POST-APPLY-VERIFIED.json"

set +e
APPLY_MIGRATIONS=YES \
  SUPABASE_BIN="$mock" \
  SUPABASE_ACCESS_TOKEN="test-only-token" \
  SUPABASE_PROJECT_REF="cuzhggjtfamlhdvbzafj" \
  EVA_PR156_RECONCILE_SOURCE_REF="$(git -C "$root" rev-parse HEAD)" \
  bash "$runner" >"$tmp/invalid.stdout" 2>"$tmp/invalid.stderr"
invalid_status=$?
set -e
test "$invalid_status" = 2
grep -F 'NO_GO_PR156_RECONCILE_APPLY_FLAG_INVALID' "$tmp/invalid.stderr" >/dev/null

printf '%s\n' 'PR156_RECONCILED_MIGRATION_RELEASE_RUNNER_TEST_PASS'
