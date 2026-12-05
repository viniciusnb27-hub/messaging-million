#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$ROOT"
MODE="${1:-all}"
# shellcheck source=scripts/eden/eva-pr156-release-head-guard.sh
source "$ROOT/scripts/eden/eva-pr156-release-head-guard.sh"
BRANCH="$(git branch --show-current)"
SHA="$(git rev-parse HEAD)"

# PR156 was squashed onto main.  The canonical one-command certification must
# therefore opt into the guard's narrow post-squash path when no caller has
# made a mode choice.  The guard still requires current origin/main to be the
# immutable sealed target, reviewed current main, and the explicit remote PR
# head; it never treats main as the Git SHA certification.
if [[ -z "${POST_SQUASH_CONTENT_EQUIVALENT+x}" ]]; then
  export POST_SQUASH_CONTENT_EQUIVALENT=1
fi
if [[ "${POST_SQUASH_CONTENT_EQUIVALENT}" == "1" && -z "${EVA_PR156_RELEASE_TARGET_SHA:-}" ]]; then
  export EVA_PR156_RELEASE_TARGET_SHA="$EVA_PR156_SEALED_RELEASE_SHA"
fi
LOG_DIR="${EVA_PR156_REMAINING_LOG_DIR:-$ROOT/.artifacts/pr156-remaining}"
RECEIPT="$LOG_DIR/receipt-${SHA}.json"
SHIM_DIR="$LOG_DIR/bin"
TOOL_DIR="$LOG_DIR/tools"
LOCK_DIR="$LOG_DIR/run.lock"
mkdir -p "$LOG_DIR" "$SHIM_DIR" "$TOOL_DIR"
export PATH="$SHIM_DIR:$PATH"

acquire_lock(){
  if mkdir "$LOCK_DIR" 2>/dev/null; then
    printf '%s\n' "$$" >"$LOCK_DIR/pid"
    trap 'rm -rf "$LOCK_DIR"' EXIT
    return 0
  fi
  local existing=""
  existing="$(cat "$LOCK_DIR/pid" 2>/dev/null || true)"
  if [[ "$existing" =~ ^[0-9]+$ ]] && kill -0 "$existing" 2>/dev/null; then
    echo "PR156_ALREADY_RUNNING pid=$existing lock=$LOCK_DIR" >&2
    exit 19
  fi
  rm -rf "$LOCK_DIR"
  mkdir "$LOCK_DIR"
  printf '%s\n' "$$" >"$LOCK_DIR/pid"
  trap 'rm -rf "$LOCK_DIR"' EXIT
}
acquire_lock

eva_pr156_release_head_guard_require_current
eva_pr156_release_head_guard_emit_record

DB_STATUS="NOT_RUN"
DOMAIN_STATUS="NOT_RUN"
PREFLIGHT_STATUS="NOT_RUN"
WARMUP_STATUS="NOT_RUN"
CERTIFY_STATUS="NOT_RUN"
SUPABASE_CMD=()

write_receipt(){
  python3 - "$RECEIPT" "$SHA" "$DB_STATUS" "$DOMAIN_STATUS" "$PREFLIGHT_STATUS" "$WARMUP_STATUS" "$CERTIFY_STATUS" "${SUPABASE_CMD[*]:-UNRESOLVED}" "$EVA_PR156_HEAD_MODE" "$EVA_PR156_RELEASE_TARGET_SHA" "$EVA_PR156_CONTENT_EQUIVALENT_TO" "$EVA_PR156_GIT_SHA_CERTIFICATION" "$EVA_PR156_CERTIFICATION_REMOTE_REF" "$EVA_PR156_CERTIFICATION_REMOTE_PR_HEAD_SHA" <<'PY'
import json, pathlib, sys, datetime
path, sha, db, domains, preflight, warmup, certify, supabase_cmd, head_mode, release_target_sha, content_equivalent_to, git_sha_certification, certification_remote_ref, certification_remote_pr_head_sha = sys.argv[1:]
payload = {
  "schemaVersion": 5,
  "id": "PR156-REMAINING-EXECUTION-RECEIPT",
  "headSha": sha,
  "capturedAt": datetime.datetime.now(datetime.timezone.utc).isoformat(),
  "reused": {
    "implementationSha": "3c229e1d14d03a96c4afebb97ed169db4fd2a285",
    "nav": "PASS",
    "academy": "PASS",
    "orchestrator": "PASS",
    "denoDirected": "PASS"
  },
  "runtime": {"supabaseCommand": supabase_cmd, "toolchainScope": "ephemeral-artifacts-only", "singleRunLock": True},
  "remaining": {
    "databaseResetPgTap": db,
    "remainingDomainStatic": domains,
    "preflight": preflight,
    "warmup": warmup,
    "certifyFull": certify
  },
  "logs": {
    "dbReset": ".artifacts/pr156-remaining/db-reset.log",
    "pgTap": ".artifacts/pr156-remaining/pgtap.log",
    "domains": ".artifacts/pr156-remaining/domains.log",
    "preflight": ".artifacts/pr156-remaining/preflight.log",
    "warmup": ".artifacts/pr156-remaining/warmup.log",
    "certify": ".artifacts/pr156-remaining/certify.log",
    "certifyArtifacts": f".artifacts/pr156-validate/full-{sha}",
    "failureReceipt": f".artifacts/pr156-validate/failure-{sha}.json"
  },
  "productionMutation": False,
  "externalEffects": False,
  "releaseHead": {
    "mode": head_mode,
    "releaseTargetSha": release_target_sha or None,
    "contentEquivalentTo": content_equivalent_to or None,
    "gitShaCertification": git_sha_certification or None,
    "certificationRemoteRef": certification_remote_ref or None,
    "certificationRemotePrHeadSha": certification_remote_pr_head_sha or None
  }
}
pathlib.Path(path).write_text(json.dumps(payload, indent=2)+"\n")
PY
}

fail_log(){
  local code="$1" log="$2" label="$3"
  write_receipt
  echo "PR156_REMAINING_FAIL stage=$label receipt=$RECEIPT" >&2
  [[ -f "$log" ]] && tail -n 40 "$log" >&2 || true
  exit "$code"
}

require_cmd(){ command -v "$1" >/dev/null 2>&1 || { write_receipt; echo "DB_ENV_BLOCKED missing=$1 receipt=$RECEIPT" >&2; exit 20; }; }

bootstrap_bun(){
  command -v bun >/dev/null 2>&1 && return 0
  require_cmd curl
  local home="$TOOL_DIR/bun"
  mkdir -p "$home"
  BUN_INSTALL="$home" curl -fsSL https://bun.sh/install | BUN_INSTALL="$home" bash >"$LOG_DIR/bun-install.log" 2>&1 || fail_log 20 "$LOG_DIR/bun-install.log" "BUN_BOOTSTRAP"
  export PATH="$home/bin:$PATH"
  command -v bun >/dev/null 2>&1 || fail_log 20 "$LOG_DIR/bun-install.log" "BUN_BOOTSTRAP"
}

bootstrap_deno(){
  if command -v deno >/dev/null 2>&1 && deno --version >/dev/null 2>&1; then return 0; fi
  require_cmd curl
  require_cmd unzip
  local home="$TOOL_DIR/deno" version="2.9.5" os arch asset url partial archive attempt
  home="$TOOL_DIR/deno"
  mkdir -p "$home/bin"
  os="$(uname -s | tr '[:upper:]' '[:lower:]')"
  arch="$(uname -m)"
  case "$os/$arch" in
    darwin/arm64) asset="deno-aarch64-apple-darwin.zip" ;;
    darwin/x86_64) asset="deno-x86_64-apple-darwin.zip" ;;
    linux/x86_64) asset="deno-x86_64-unknown-linux-gnu.zip" ;;
    linux/aarch64|linux/arm64) asset="deno-aarch64-unknown-linux-gnu.zip" ;;
    *) write_receipt; echo "DB_ENV_BLOCKED unsupported_deno_platform=$os/$arch receipt=$RECEIPT" >&2; exit 20 ;;
  esac
  url="https://github.com/denoland/deno/releases/download/v${version}/${asset}"
  archive="$home/bin/deno.zip"
  partial="$archive.part"
  rm -f "$partial" "$archive" "$home/bin/deno"
  : >"$LOG_DIR/deno-install.log"
  for attempt in 1 2 3 4 5; do
    echo "DENO_DOWNLOAD attempt=$attempt url=$url" >>"$LOG_DIR/deno-install.log"
    rm -f "$partial"
    if curl -fL --retry 3 --retry-all-errors --retry-delay 2 --connect-timeout 20 --max-time 600 -o "$partial" "$url" >>"$LOG_DIR/deno-install.log" 2>&1 \
      && unzip -tq "$partial" >>"$LOG_DIR/deno-install.log" 2>&1; then
      mv "$partial" "$archive"
      unzip -oq "$archive" -d "$home/bin" >>"$LOG_DIR/deno-install.log" 2>&1 || continue
      chmod +x "$home/bin/deno"
      if "$home/bin/deno" --version >>"$LOG_DIR/deno-install.log" 2>&1; then
        export PATH="$home/bin:$PATH"
        return 0
      fi
    fi
    echo "DENO_DOWNLOAD_RETRY attempt=$attempt" >>"$LOG_DIR/deno-install.log"
    sleep $((attempt * 2))
  done
  rm -f "$partial"
  fail_log 20 "$LOG_DIR/deno-install.log" "DENO_BOOTSTRAP"
}

ensure_node_compat(){
  if command -v node >/dev/null 2>&1; then return 0; fi
  bootstrap_bun
  cat >"$SHIM_DIR/node" <<'EOF'
#!/usr/bin/env bash
exec bun "$@"
EOF
  chmod +x "$SHIM_DIR/node"
}

resolve_supabase(){
  # A prior interrupted run may leave a shim first in PATH. Never treat that
  # generated shim as an installed CLI, otherwise its self-invocation recurses.
  rm -f "$SHIM_DIR/supabase"
  if command -v supabase >/dev/null 2>&1; then
    SUPABASE_CMD=(supabase)
  elif command -v npx >/dev/null 2>&1; then
    cat >"$SHIM_DIR/supabase" <<'EOF'
#!/usr/bin/env bash
exec npx --yes supabase@2.111.0 "$@"
EOF
    chmod +x "$SHIM_DIR/supabase"
    SUPABASE_CMD=(supabase)
  elif command -v bunx >/dev/null 2>&1; then
    cat >"$SHIM_DIR/supabase" <<'EOF'
#!/usr/bin/env bash
PATH="${PATH#*:}" exec bunx --package=supabase@2.111.0 supabase "$@"
EOF
    chmod +x "$SHIM_DIR/supabase"
    SUPABASE_CMD=(supabase)
  else
    require_cmd curl
    require_cmd tar
    local version="2.111.0" os arch target asset url archive checksums expected actual
    os="$(uname -s | tr '[:upper:]' '[:lower:]')"
    arch="$(uname -m)"
    case "$os/$arch" in
      darwin/arm64) target="darwin_arm64" ;;
      darwin/x86_64) target="darwin_amd64" ;;
      linux/x86_64) target="linux_amd64" ;;
      linux/aarch64|linux/arm64) target="linux_arm64" ;;
      *) write_receipt; echo "DB_ENV_BLOCKED unsupported_supabase_platform=$os/$arch receipt=$RECEIPT" >&2; exit 20 ;;
    esac
    asset="supabase_${version}_${target}.tar.gz"
    url="https://github.com/supabase/cli/releases/download/v${version}"
    archive="$TOOL_DIR/$asset"
    checksums="$TOOL_DIR/supabase_${version}_checksums.txt"
    rm -f "$archive.part" "$checksums.part"
    curl -fL --retry 5 --retry-all-errors --retry-delay 2 --connect-timeout 20 --max-time 600 -o "$archive.part" "$url/$asset" >"$LOG_DIR/supabase-download.log" 2>&1 || fail_log 20 "$LOG_DIR/supabase-download.log" "SUPABASE_CLI_DOWNLOAD"
    curl -fL --retry 5 --retry-all-errors --retry-delay 2 --connect-timeout 20 --max-time 120 -o "$checksums.part" "$url/supabase_${version}_checksums.txt" >>"$LOG_DIR/supabase-download.log" 2>&1 || fail_log 20 "$LOG_DIR/supabase-download.log" "SUPABASE_CLI_CHECKSUM_DOWNLOAD"
    mv "$archive.part" "$archive"
    mv "$checksums.part" "$checksums"
    expected="$(awk -v f="$asset" '$2==f || $2=="*"f {print $1; exit}' "$checksums")"
    if command -v shasum >/dev/null 2>&1; then actual="$(shasum -a 256 "$archive" | awk '{print $1}')"; else require_cmd sha256sum; actual="$(sha256sum "$archive" | awk '{print $1}')"; fi
    [[ -n "$expected" && "$expected" == "$actual" ]] || { echo "checksum mismatch expected=$expected actual=$actual" >"$LOG_DIR/supabase-checksum.log"; rm -f "$archive"; fail_log 20 "$LOG_DIR/supabase-checksum.log" "SUPABASE_CLI_CHECKSUM"; }
    rm -f "$SHIM_DIR/supabase"
    tar -xzf "$archive" -C "$SHIM_DIR" >"$LOG_DIR/supabase-extract.log" 2>&1 || fail_log 20 "$LOG_DIR/supabase-extract.log" "SUPABASE_CLI_EXTRACT"
    chmod +x "$SHIM_DIR/supabase"
    SUPABASE_CMD=(supabase)
  fi
  "${SUPABASE_CMD[@]}" --version >"$LOG_DIR/supabase-version.log" 2>&1 || fail_log 20 "$LOG_DIR/supabase-version.log" "SUPABASE_CLI_RESOLVE"
}

bootstrap_toolchain(){
  require_cmd python3
  require_cmd docker
  docker info >/dev/null 2>&1 || { write_receipt; echo "DB_ENV_BLOCKED docker_not_ready receipt=$RECEIPT" >&2; exit 21; }
  bootstrap_bun
  bootstrap_deno
  ensure_node_compat
  resolve_supabase
  printf 'git=%s\nnode=%s\nbun=%s\ndeno=%s\nsupabase=%s\npython3=%s\ndocker=%s\n' \
    "$(command -v git)" "$(command -v node)" "$(command -v bun)" "$(command -v deno)" "$(command -v supabase)" "$(command -v python3)" "$(command -v docker)" >"$LOG_DIR/toolchain.log"
}

env_check(){
  bootstrap_toolchain
  echo "PR156_DB_ENV_READY supabase=$(command -v supabase) bun=$(command -v bun) deno=$(command -v deno)"
}

db_only(){
  env_check
  if ! supabase status >/dev/null 2>&1; then
    supabase start -x studio,imgproxy,mailpit,edge-runtime,logflare,vector,supavisor >"$LOG_DIR/supabase-start.log" 2>&1 || fail_log 22 "$LOG_DIR/supabase-start.log" "SUPABASE_START"
  fi
  supabase db reset --local --no-seed >"$LOG_DIR/db-reset.log" 2>&1 || fail_log 23 "$LOG_DIR/db-reset.log" "DB_RESET"
  supabase test db --local supabase/tests/database >"$LOG_DIR/pgtap.log" 2>&1 || fail_log 24 "$LOG_DIR/pgtap.log" "PGTAP"
  DB_STATUS="PASS"
  write_receipt
  echo "PR156_DB_PGTAP_PASS"
}

domains_only(){
  : >"$LOG_DIR/domains.log"
  local validators=(
    "node scripts/eden/verify-eden-brain-under5.mjs"
    "node scripts/eden/validate-eva-financial-intelligence-contract.mjs"
    "node scripts/eden/validate-eva-finance-maximum-completeness-contract.mjs"
    "node scripts/eden/validate-eva-financial-health-contract.mjs"
    "node scripts/eden/validate-eva-agent-context-contract.mjs"
    "node scripts/eden/validate-eva-clinic-native-contract.mjs"
    "node scripts/eden/validate-eva-operating-system-core.mjs"
  )
  for command in "${validators[@]}"; do
    echo "> $command" >>"$LOG_DIR/domains.log"
    bash -lc "export PATH='$PATH'; $command" >>"$LOG_DIR/domains.log" 2>&1 || fail_log 25 "$LOG_DIR/domains.log" "DOMAINS"
  done
  DOMAIN_STATUS="PASS"
  write_receipt
  echo "PR156_REMAINING_DOMAIN_STATIC_PASS"
}

certify_only(){
  export PATH
  if PREFLIGHT_ONLY=1 bash scripts/eden/eva-pr156-codex-validate-only.sh >"$LOG_DIR/preflight.log" 2>&1; then
    PREFLIGHT_STATUS="PASS"
  else
    fail_log 26 "$LOG_DIR/preflight.log" "PREFLIGHT"
  fi

  if WARMUP_ONLY=1 bash scripts/eden/eva-pr156-codex-validate-only.sh >"$LOG_DIR/warmup.log" 2>&1; then
    WARMUP_STATUS="PASS"
  else
    fail_log 27 "$LOG_DIR/warmup.log" "WARMUP"
  fi

  if CERTIFY_FULL=1 bash scripts/eden/eva-pr156-codex-validate-only.sh >"$LOG_DIR/certify.log" 2>&1; then
    CERTIFY_STATUS="PASS"
  else
    CERTIFY_STATUS="FAIL"
    write_receipt
    failure=".artifacts/pr156-validate/failure-$(git rev-parse HEAD).json"
    echo "PR156_CERTIFY_FAILED receipt=$RECEIPT failureReceipt=$failure" >&2
    tail -n 40 "$LOG_DIR/certify.log" >&2 || true
    exit 30
  fi
  write_receipt
  echo "PR156_CERTIFY_FULL_PASS"
}

case "$MODE" in
  guard)
    write_receipt
    echo "PR156_REMAINING_GUARD_PASS"
    ;;
  env) env_check; write_receipt ;;
  db) db_only ;;
  domains) bootstrap_toolchain; domains_only ;;
  certify) env_check; certify_only ;;
  all)
    db_only
    domains_only
    certify_only
    write_receipt
    node scripts/eden/eva-pr156-build-evidence-pack.mjs >"$LOG_DIR/evidence-pack.log" 2>&1 || fail_log 31 "$LOG_DIR/evidence-pack.log" "EVIDENCE_PACK"
    echo "PR156_REMAINING_ONLY_PASS receipt=$RECEIPT evidencePack=$LOG_DIR/evidence-pack-${SHA}.json next=close_proof_ledgers_and_seal"
    ;;
  *) echo "usage: $0 guard|env|db|domains|certify|all" >&2; exit 64 ;;
esac
