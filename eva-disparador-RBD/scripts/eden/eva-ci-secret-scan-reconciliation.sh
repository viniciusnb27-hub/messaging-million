#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-check}"
ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$ROOT"
GIT_COMMON_DIR="$(git rev-parse --path-format=absolute --git-common-dir)"
[[ -d "$GIT_COMMON_DIR" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_GIT_COMMON_DIR_MISSING:$GIT_COMMON_DIR"
  exit 2
}

MACHINE="docs/eden/specs/eva-ci-secret-scan-historical-finding-20260818.yaml"
AUTHORITY="docs/eden/EDEN-CI-SECRET-SCAN-HISTORICAL-FINDING-20260818.md"
IGNORE_FILE=".gitleaksignore"
CI_WORKFLOW=".github/workflows/ci.yml"
SUPERIOR_MANIFEST="docs/eden/specs/eva-final-business-operating-system-20260818.yaml"
SUPERIOR_RUNNER="scripts/eden/eva-final-business-operating-system.sh"

HISTORICAL_COMMIT="bf4771322e066e20d4b3ddfa51d2002dc6223189"
REPORTED_PATH="docs/eden/prebuild/mcp/full-control-plane-prebuild.ts"
REPORTED_LINE=600
EXPECTED_CHANGED_PATH="docs/eden/specs/eva-mcp-live-clients-overlay-20260817.yaml"
FINGERPRINT="${HISTORICAL_COMMIT}:${REPORTED_PATH}:generic-api-key:${REPORTED_LINE}"
SECOND_HISTORICAL_COMMIT="db58fbface16951c1ff7a79bf9a07c5a6921ab52"
SECOND_REPORTED_PATH="supabase/functions/bridge-sync-user/index.ts"
SECOND_REPORTED_LINE=3
SECOND_FINGERPRINT="${SECOND_HISTORICAL_COMMIT}:${SECOND_REPORTED_PATH}:generic-api-key:${SECOND_REPORTED_LINE}"
THIRD_HISTORICAL_COMMIT="80b0bc6bb2e0857adbd78dfb8f316a33183ecfcc"
THIRD_REPORTED_PATH="supabase/functions/inventory.json"
THIRD_REPORTED_LINE=448
THIRD_FINGERPRINT="${THIRD_HISTORICAL_COMMIT}:${THIRD_REPORTED_PATH}:generic-api-key:${THIRD_REPORTED_LINE}"
FOURTH_HISTORICAL_COMMIT="2f943bdd6f7dfd90c351952bf7442407ac9dced5"
FOURTH_REPORTED_PATH="scripts/voice/activate-continuous-voice.mjs"
FOURTH_FINGERPRINT="${FOURTH_HISTORICAL_COMMIT}:${FOURTH_REPORTED_PATH}:generic-api-key:22"
FOURTH_LINE_SHA256="825654fa0a08990286c58f7516c4368c1b5f6e3f5a73abdc5f8234a62085b0f7"
FIFTH_HISTORICAL_COMMIT="1efde70760f83e4cc307d47835f67030bb9c7370"
FIFTH_REPORTED_PATH="supabase/tests/database/eva_campaign_reply_activation.test.sql"
FIFTH_REPORTED_LINE=92
FIFTH_FINGERPRINT="${FIFTH_HISTORICAL_COMMIT}:${FIFTH_REPORTED_PATH}:generic-api-key:${FIFTH_REPORTED_LINE}"
FIFTH_FILE_SHA256="a9c01703463e00250a949c2036d9547ddf6942226f58eb90d1618c5ac236af19"
FIFTH_LINE_SHA256="79fbbbc44242564cba4a006739408452e1357f6e6868aa763d13b34d7b55c09d"
SIXTH_HISTORICAL_COMMIT="6f0469f641ff9296781b273ec7eece94f65c47fd"
SIXTH_REPORTED_PATH="tests/unit/patient-password-recovery-handler.test.ts"
SIXTH_REPORTED_LINE=121
SIXTH_FINGERPRINT="${SIXTH_HISTORICAL_COMMIT}:${SIXTH_REPORTED_PATH}:generic-api-key:${SIXTH_REPORTED_LINE}"
SIXTH_FILE_SHA256="f2f7b04526aaa60ace63ccebcb8d6bc519fcc699330950011ae37f2d19fdae51"
SIXTH_LINE_SHA256="3f861c50d3c2819e16c7604ace235689401a31c421bb7fe92a8a72b2b7c65160"
SEVENTH_HISTORICAL_COMMIT="b4b75d26f03623f811ac5fa41571decc5766a90b"
SEVENTH_REPORTED_PATH="tests/unit/clinic-entry-page.test.tsx"
SEVENTH_REPORTED_LINE=20
SEVENTH_FINGERPRINT="${SEVENTH_HISTORICAL_COMMIT}:${SEVENTH_REPORTED_PATH}:generic-api-key:${SEVENTH_REPORTED_LINE}"
SEVENTH_FILE_SHA256="d98ac162593bcd064103ff0d79cb525866afd2b151904258a756ab3b8f96b14b"
SEVENTH_LINE_SHA256="73016e87ff57887eb6cc9b148086e274d113c50d470b6bc1c268a02be14aecb6"
EIGHTH_HISTORICAL_COMMIT="e5ded9a5460d8d156136e08408896ec4e958ac87"
EIGHTH_REPORTED_PATH="supabase/tests/database/eva_grupo_de_chips.test.sql"
EIGHTH_REPORTED_LINE=155
EIGHTH_FINGERPRINT="${EIGHTH_HISTORICAL_COMMIT}:${EIGHTH_REPORTED_PATH}:generic-api-key:${EIGHTH_REPORTED_LINE}"
EIGHTH_FILE_SHA256="788f2444b58e0351a58cd5019fcc931095688664dd83d18bed1bb78ad067a869"
EIGHTH_LINE_SHA256="b682f089b1de8e38d31d40edb117a46098b1fbd986f1267b78d4c772a61960c6"
NINTH_HISTORICAL_COMMIT="419a2b7d26a18c98b63202a4f6416dc80348c2da"
NINTH_REPORTED_PATH="tests/unit/paglog-acceptance.test.ts"
NINTH_REPORTED_LINE=41
NINTH_FINGERPRINT="${NINTH_HISTORICAL_COMMIT}:${NINTH_REPORTED_PATH}:generic-api-key:${NINTH_REPORTED_LINE}"
NINTH_FILE_SHA256="3c7fa947063eb63addb54fa3851e87eac8110fa51bd9c8a4cee91ce6c231da02"
NINTH_LINE_SHA256="a6c6ba2d975c5737af345598207c69913e936026f989ad10072ba79bcb7277cd"
TENTH_HISTORICAL_COMMIT="a45fafa58a5dadb097a245c40ad378499c94bd6f"
TENTH_REPORTED_PATH="tests/unit/scheduler-pedidos-logistics-sweep.test.ts"
TENTH_REPORTED_LINE=11
TENTH_FINGERPRINT="${TENTH_HISTORICAL_COMMIT}:${TENTH_REPORTED_PATH}:generic-api-key:${TENTH_REPORTED_LINE}"
TENTH_FILE_SHA256="f98537259593c89284884a3119f409ba8b21fe3d478134d59f475d10af957282"
TENTH_LINE_SHA256="e4de0372064d4085c3586f703e76d91ffc29d8e67605b9ee283db9799e33eafd"
ELEVENTH_HISTORICAL_COMMIT="616c471fa62803ca042747666878338f2121e40b"
ELEVENTH_REPORTED_PATH="tests/unit/pedidos-whatsapp.test.ts"
ELEVENTH_REPORTED_LINE=128
ELEVENTH_FINGERPRINT="${ELEVENTH_HISTORICAL_COMMIT}:${ELEVENTH_REPORTED_PATH}:generic-api-key:${ELEVENTH_REPORTED_LINE}"
ELEVENTH_FILE_SHA256="889ddfc64fd502599fc360723d9dd1330ef96fe96c6f07d16627b9fecce52fd5"
ELEVENTH_LINE_SHA256="f7f771877f496405c7c45297f4f6fc394ed11ee6e8060962f0a7c234f368e453"
TWELFTH_HISTORICAL_COMMIT="000bbf1d02e162e34c1bc94172bddec67412d812"
TWELFTH_REPORTED_PATH="tests/unit/pedidos-logistics-partners.test.ts"
TWELFTH_REPORTED_LINE=204
TWELFTH_FINGERPRINT="${TWELFTH_HISTORICAL_COMMIT}:${TWELFTH_REPORTED_PATH}:generic-api-key:${TWELFTH_REPORTED_LINE}"
TWELFTH_FILE_SHA256="e57c9d931afb3d8baa2835d28cf8f45a4ec558ed88e357dd5ddae889657a574e"
TWELFTH_LINE_SHA256="a26b4a09d9a204957c05bf2bd522c09e6d141bfe734a4fbe24de1fe56a732815"
THIRTEENTH_HISTORICAL_COMMIT="1df88d2c6cc6131eb0d57f6c3b8fcf848776dc75"
THIRTEENTH_REPORTED_PATH="tests/unit/pedidos-logistics-partners.test.ts"
THIRTEENTH_REPORTED_LINE=82
THIRTEENTH_FINGERPRINT="${THIRTEENTH_HISTORICAL_COMMIT}:${THIRTEENTH_REPORTED_PATH}:generic-api-key:${THIRTEENTH_REPORTED_LINE}"
THIRTEENTH_FILE_SHA256="48740d5f719a2479d8825eeaa0c464ad86e5708f3f4229aba641533efc74ef20"
THIRTEENTH_LINE_SHA256="73e00271cf4d205b6b4c3f85a839b7e9452a17b7e96f5152c381cbb7344100da"
FOURTEENTH_HISTORICAL_COMMIT="e8e7af95004f83879baca5611fb99d4801b9c40d"
FOURTEENTH_REPORTED_PATH="tests/unit/pedidos-logistics-foody.test.ts"
FOURTEENTH_REPORTED_LINE=26
FOURTEENTH_FINGERPRINT="${FOURTEENTH_HISTORICAL_COMMIT}:${FOURTEENTH_REPORTED_PATH}:generic-api-key:${FOURTEENTH_REPORTED_LINE}"
FOURTEENTH_FILE_SHA256="614428cf309a0baa371427f9a44ff879bccaae20d3a5c12b305fb749893fda79"
FOURTEENTH_LINE_SHA256="ee95846c9ce719f13c143189b2f1a2a9cc2eb45ac9fcab4d882f201332001de1"
FIFTEENTH_HISTORICAL_COMMIT="edec56461c52f602d18e44c676a0bc425fa31713"
FIFTEENTH_REPORTED_PATH="tests/unit/mobipedidos-od-order-api-panel.test.tsx"
FIFTEENTH_REPORTED_LINE=18
FIFTEENTH_FINGERPRINT="${FIFTEENTH_HISTORICAL_COMMIT}:${FIFTEENTH_REPORTED_PATH}:generic-api-key:${FIFTEENTH_REPORTED_LINE}"
FIFTEENTH_FILE_SHA256="a018191d95daee2ad6e324d0574b642e80ce11e8b6bbe6259306cd2dffbafd33"
FIFTEENTH_LINE_SHA256="46a9c709b75916f78dbea469aa5c9a4435b5db23054996f5e3cbcc5522865a88"
GITLEAKS_IMAGE="ghcr.io/gitleaks/gitleaks@sha256:e1b35e12a8c6fa8901f060459cfb6b2fc4c484d3afbe3b029733a3bbfab07055"

required=(
  "$MACHINE"
  "$AUTHORITY"
  "$IGNORE_FILE"
  "$CI_WORKFLOW"
  "$SUPERIOR_MANIFEST"
  "$SUPERIOR_RUNNER"
)

for file in "${required[@]}"; do
  [[ -f "$file" ]] || {
    echo "NO_GO_SECRET_SCAN_RECONCILIATION_MISSING:$file"
    exit 2
  }
done

grep -q "status: MANDATORY_CROSS_CUTTING_CONTROL" "$MACHINE" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_MACHINE_STATUS"
  exit 3
}
grep -q "ci_secret_scan_reconciliation:" "$SUPERIOR_MANIFEST" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_NOT_IN_SUPER_IMPLEMENTATION"
  exit 4
}
grep -q "GITLEAKS_HISTORICAL_FALSE_POSITIVE_RECONCILED" "$SUPERIOR_MANIFEST" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_OUTCOME"
  exit 5
}
grep -q "scripts/eden/eva-ci-secret-scan-reconciliation.sh verify" "$CI_WORKFLOW" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_CI_WIRING"
  exit 6
}
grep -qF "$GITLEAKS_IMAGE" "$CI_WORKFLOW" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_PINNED_SCANNER"
  exit 7
}

ignore_entries=()
while IFS= read -r ignore_entry; do
  ignore_entries+=("$ignore_entry")
done < <(grep -Ev '^[[:space:]]*(#|$)' "$IGNORE_FILE" || true)
[[ "${#ignore_entries[@]}" -eq 15 ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_IGNORE_COUNT:${#ignore_entries[@]}"
  exit 8
}
grep -Fxq "$FINGERPRINT" "$IGNORE_FILE" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_IGNORE_NOT_EXACT"
  exit 9
}
grep -Fxq "$SECOND_FINGERPRINT" "$IGNORE_FILE" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_SECOND_IGNORE_NOT_EXACT"
  exit 9
}
grep -Fxq "$THIRD_FINGERPRINT" "$IGNORE_FILE" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_THIRD_IGNORE_NOT_EXACT"
  exit 9
}
grep -Fxq "$FOURTH_FINGERPRINT" "$IGNORE_FILE" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_FOURTH_IGNORE_NOT_EXACT"
  exit 9
}
grep -Fxq "$FIFTH_FINGERPRINT" "$IGNORE_FILE" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_FIFTH_IGNORE_NOT_EXACT"
  exit 9
}
grep -Fxq "$SIXTH_FINGERPRINT" "$IGNORE_FILE" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_SIXTH_IGNORE_NOT_EXACT"
  exit 9
}
grep -Fxq "$SEVENTH_FINGERPRINT" "$IGNORE_FILE" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_SEVENTH_IGNORE_NOT_EXACT"
  exit 9
}
grep -Fxq "$EIGHTH_FINGERPRINT" "$IGNORE_FILE" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_EIGHTH_IGNORE_NOT_EXACT"
  exit 9
}
grep -Fxq "$NINTH_FINGERPRINT" "$IGNORE_FILE" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_NINTH_IGNORE_NOT_EXACT"
  exit 9
}
grep -Fxq "$TENTH_FINGERPRINT" "$IGNORE_FILE" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_TENTH_IGNORE_NOT_EXACT"
  exit 9
}
grep -Fxq "$ELEVENTH_FINGERPRINT" "$IGNORE_FILE" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_ELEVENTH_IGNORE_NOT_EXACT"
  exit 9
}
grep -Fxq "$TWELFTH_FINGERPRINT" "$IGNORE_FILE" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_TWELFTH_IGNORE_NOT_EXACT"
  exit 9
}
grep -Fxq "$THIRTEENTH_FINGERPRINT" "$IGNORE_FILE" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_THIRTEENTH_IGNORE_NOT_EXACT"
  exit 9
}
grep -Fxq "$FOURTEENTH_FINGERPRINT" "$IGNORE_FILE" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_FOURTEENTH_IGNORE_NOT_EXACT"
  exit 9
}
grep -Fxq "$FIFTEENTH_FINGERPRINT" "$IGNORE_FILE" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_FIFTEENTH_IGNORE_NOT_EXACT"
  exit 9
}
if ! git cat-file -e "${FOURTH_HISTORICAL_COMMIT}^{commit}" 2>/dev/null; then
  git fetch --quiet --no-tags --depth=2 origin "$FOURTH_HISTORICAL_COMMIT" || {
    echo "NO_GO_SECRET_SCAN_RECONCILIATION_FOURTH_COMMIT_FETCH_FAILED"
    exit 11
  }
fi
# The reviewed line is a public deterministic operation label, not a credential.
# Pin the entire immutable line so the exception cannot silently cover other text.
fourth_line_hash="$(git show "${FOURTH_HISTORICAL_COMMIT}:${FOURTH_REPORTED_PATH}" | node -e '
  let source="";
  process.stdin.on("data",chunk=>source+=chunk).on("end",()=>
    process.stdout.write(require("node:crypto").createHash("sha256").update(source.split("\n")[21] || "").digest("hex")));
')"
[[ "$fourth_line_hash" == "$FOURTH_LINE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_FOURTH_CONTENT_CHANGED"
  exit 13
}

if [[ -f .gitleaks.toml ]] && grep -qiE 'disabledRules[[:space:]]*=.*generic-api-key' .gitleaks.toml; then
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_RULE_DISABLED"
  exit 10
fi

if ! git cat-file -e "${HISTORICAL_COMMIT}^{commit}" 2>/dev/null; then
  # CI checkouts are intentionally shallow.  The reconciliation is based on
  # one immutable historical commit and its parent, so fetch only that small
  # proof window instead of weakening or skipping the scan contract.
  git fetch --quiet --no-tags --depth=2 origin "$HISTORICAL_COMMIT" || {
    echo "NO_GO_SECRET_SCAN_RECONCILIATION_COMMIT_FETCH_FAILED"
    exit 11
  }
fi
git cat-file -e "${HISTORICAL_COMMIT}^{commit}" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_COMMIT_MISSING"
  exit 11
}
PARENT_COMMIT="$(git rev-parse "${HISTORICAL_COMMIT}^" 2>/dev/null)" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_PARENT_MISSING"
  exit 11
}
git cat-file -e "${HISTORICAL_COMMIT}:${REPORTED_PATH}" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_REPORTED_BLOB_MISSING"
  exit 12
}

parent_blob="$(git rev-parse "${PARENT_COMMIT}:${REPORTED_PATH}")"
commit_blob="$(git rev-parse "${HISTORICAL_COMMIT}:${REPORTED_PATH}")"
[[ "$parent_blob" == "$commit_blob" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_BLOB_CHANGED"
  exit 13
}

git diff --quiet "$PARENT_COMMIT" "$HISTORICAL_COMMIT" -- "$REPORTED_PATH" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_PATH_CHANGED"
  exit 14
}

changed_files=()
while IFS= read -r changed_file; do
  changed_files+=("$changed_file")
done < <(git diff --name-only "$PARENT_COMMIT" "$HISTORICAL_COMMIT")
[[ "${#changed_files[@]}" -eq 1 && "${changed_files[0]}" == "$EXPECTED_CHANGED_PATH" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_COMMIT_SCOPE_MISMATCH"
  printf '%s\n' "${changed_files[@]}"
  exit 15
}

historical_line_count="$(git show "${HISTORICAL_COMMIT}:${REPORTED_PATH}" | awk 'END { print NR }')"
[[ "$historical_line_count" -lt "$REPORTED_LINE" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_REPORTED_LINE_EXISTS:$historical_line_count"
  exit 16
}

if ! git cat-file -e "${FIFTH_HISTORICAL_COMMIT}^{commit}" 2>/dev/null; then
  git fetch --quiet --no-tags --depth=2 origin "$FIFTH_HISTORICAL_COMMIT" || {
    echo "NO_GO_SECRET_SCAN_RECONCILIATION_FIFTH_COMMIT_FETCH_FAILED"
    exit 11
  }
fi
git cat-file -e "${FIFTH_HISTORICAL_COMMIT}:${FIFTH_REPORTED_PATH}" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_FIFTH_REPORTED_BLOB_MISSING"
  exit 12
}
fifth_file_hash="$(git show "${FIFTH_HISTORICAL_COMMIT}:${FIFTH_REPORTED_PATH}" | shasum -a 256 | awk '{print $1}')"
[[ "$fifth_file_hash" == "$FIFTH_FILE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_FIFTH_FILE_CONTENT_CHANGED"
  exit 13
}
fifth_line_hash="$(git show "${FIFTH_HISTORICAL_COMMIT}:${FIFTH_REPORTED_PATH}" | awk -v line="$FIFTH_REPORTED_LINE" 'NR == line { printf "%s", $0 }' | shasum -a 256 | awk '{print $1}')"
[[ "$fifth_line_hash" == "$FIFTH_LINE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_FIFTH_LINE_CONTENT_CHANGED"
  exit 13
}
fifth_line_count="$(git show "${FIFTH_HISTORICAL_COMMIT}:${FIFTH_REPORTED_PATH}" | awk 'END { print NR }')"
[[ "$fifth_line_count" -ge "$FIFTH_REPORTED_LINE" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_FIFTH_REPORTED_LINE_MISSING"
  exit 16
}

if ! git cat-file -e "${SIXTH_HISTORICAL_COMMIT}^{commit}" 2>/dev/null; then
  git fetch --quiet --no-tags --depth=2 origin "$SIXTH_HISTORICAL_COMMIT" || {
    echo "NO_GO_SECRET_SCAN_RECONCILIATION_SIXTH_COMMIT_FETCH_FAILED"
    exit 11
  }
fi
git cat-file -e "${SIXTH_HISTORICAL_COMMIT}:${SIXTH_REPORTED_PATH}" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_SIXTH_REPORTED_BLOB_MISSING"
  exit 12
}
sixth_file_hash="$(git show "${SIXTH_HISTORICAL_COMMIT}:${SIXTH_REPORTED_PATH}" | shasum -a 256 | awk '{print $1}')"
[[ "$sixth_file_hash" == "$SIXTH_FILE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_SIXTH_FILE_CONTENT_CHANGED"
  exit 13
}
sixth_line_hash="$(git show "${SIXTH_HISTORICAL_COMMIT}:${SIXTH_REPORTED_PATH}" | awk -v line="$SIXTH_REPORTED_LINE" 'NR == line { printf "%s", $0 }' | shasum -a 256 | awk '{print $1}')"
[[ "$sixth_line_hash" == "$SIXTH_LINE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_SIXTH_LINE_CONTENT_CHANGED"
  exit 13
}
sixth_line_count="$(git show "${SIXTH_HISTORICAL_COMMIT}:${SIXTH_REPORTED_PATH}" | awk 'END { print NR }')"
[[ "$sixth_line_count" -ge "$SIXTH_REPORTED_LINE" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_SIXTH_REPORTED_LINE_MISSING"
  exit 16
}

if ! git cat-file -e "${SEVENTH_HISTORICAL_COMMIT}^{commit}" 2>/dev/null; then
  git fetch --quiet --no-tags --depth=2 origin "$SEVENTH_HISTORICAL_COMMIT" || {
    echo "NO_GO_SECRET_SCAN_RECONCILIATION_SEVENTH_COMMIT_FETCH_FAILED"
    exit 11
  }
fi
git cat-file -e "${SEVENTH_HISTORICAL_COMMIT}:${SEVENTH_REPORTED_PATH}" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_SEVENTH_REPORTED_BLOB_MISSING"
  exit 12
}
seventh_file_hash="$(git show "${SEVENTH_HISTORICAL_COMMIT}:${SEVENTH_REPORTED_PATH}" | shasum -a 256 | awk '{print $1}')"
[[ "$seventh_file_hash" == "$SEVENTH_FILE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_SEVENTH_FILE_CONTENT_CHANGED"
  exit 13
}
seventh_line_hash="$(git show "${SEVENTH_HISTORICAL_COMMIT}:${SEVENTH_REPORTED_PATH}" | awk -v line="$SEVENTH_REPORTED_LINE" 'NR == line { printf "%s", $0 }' | shasum -a 256 | awk '{print $1}')"
[[ "$seventh_line_hash" == "$SEVENTH_LINE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_SEVENTH_LINE_CONTENT_CHANGED"
  exit 13
}
seventh_line_count="$(git show "${SEVENTH_HISTORICAL_COMMIT}:${SEVENTH_REPORTED_PATH}" | awk 'END { print NR }')"
[[ "$seventh_line_count" -ge "$SEVENTH_REPORTED_LINE" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_SEVENTH_REPORTED_LINE_MISSING"
  exit 16
}

if ! git cat-file -e "${EIGHTH_HISTORICAL_COMMIT}^{commit}" 2>/dev/null; then
  git fetch --quiet --no-tags --depth=2 origin "$EIGHTH_HISTORICAL_COMMIT" || {
    echo "NO_GO_SECRET_SCAN_RECONCILIATION_EIGHTH_COMMIT_FETCH_FAILED"
    exit 11
  }
fi
git cat-file -e "${EIGHTH_HISTORICAL_COMMIT}:${EIGHTH_REPORTED_PATH}" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_EIGHTH_REPORTED_BLOB_MISSING"
  exit 12
}
eighth_file_hash="$(git show "${EIGHTH_HISTORICAL_COMMIT}:${EIGHTH_REPORTED_PATH}" | shasum -a 256 | awk '{print $1}')"
[[ "$eighth_file_hash" == "$EIGHTH_FILE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_EIGHTH_FILE_CONTENT_CHANGED"
  exit 13
}
eighth_line_hash="$(git show "${EIGHTH_HISTORICAL_COMMIT}:${EIGHTH_REPORTED_PATH}" | awk -v line="$EIGHTH_REPORTED_LINE" 'NR == line { printf "%s", $0 }' | shasum -a 256 | awk '{print $1}')"
[[ "$eighth_line_hash" == "$EIGHTH_LINE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_EIGHTH_LINE_CONTENT_CHANGED"
  exit 13
}
eighth_line_count="$(git show "${EIGHTH_HISTORICAL_COMMIT}:${EIGHTH_REPORTED_PATH}" | awk 'END { print NR }')"
[[ "$eighth_line_count" -ge "$EIGHTH_REPORTED_LINE" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_EIGHTH_REPORTED_LINE_MISSING"
  exit 16
}

if ! git cat-file -e "${NINTH_HISTORICAL_COMMIT}^{commit}" 2>/dev/null; then
  git fetch --quiet --no-tags --depth=2 origin "$NINTH_HISTORICAL_COMMIT" || {
    echo "NO_GO_SECRET_SCAN_RECONCILIATION_NINTH_COMMIT_FETCH_FAILED"
    exit 11
  }
fi
git cat-file -e "${NINTH_HISTORICAL_COMMIT}:${NINTH_REPORTED_PATH}" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_NINTH_REPORTED_BLOB_MISSING"
  exit 12
}
ninth_file_hash="$(git show "${NINTH_HISTORICAL_COMMIT}:${NINTH_REPORTED_PATH}" | shasum -a 256 | awk '{print $1}')"
[[ "$ninth_file_hash" == "$NINTH_FILE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_NINTH_FILE_CONTENT_CHANGED"
  exit 13
}
ninth_line_hash="$(git show "${NINTH_HISTORICAL_COMMIT}:${NINTH_REPORTED_PATH}" | awk -v line="$NINTH_REPORTED_LINE" 'NR == line { printf "%s", $0 }' | shasum -a 256 | awk '{print $1}')"
[[ "$ninth_line_hash" == "$NINTH_LINE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_NINTH_LINE_CONTENT_CHANGED"
  exit 13
}
ninth_line_count="$(git show "${NINTH_HISTORICAL_COMMIT}:${NINTH_REPORTED_PATH}" | awk 'END { print NR }')"
[[ "$ninth_line_count" -ge "$NINTH_REPORTED_LINE" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_NINTH_REPORTED_LINE_MISSING"
  exit 16
}
if ! git cat-file -e "${TENTH_HISTORICAL_COMMIT}^{commit}" 2>/dev/null; then
  git fetch --quiet --no-tags --depth=2 origin "$TENTH_HISTORICAL_COMMIT" || {
    echo "NO_GO_SECRET_SCAN_RECONCILIATION_TENTH_COMMIT_FETCH_FAILED"
    exit 11
  }
fi
git cat-file -e "${TENTH_HISTORICAL_COMMIT}:${TENTH_REPORTED_PATH}" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_TENTH_REPORTED_BLOB_MISSING"
  exit 12
}
tenth_file_hash="$(git show "${TENTH_HISTORICAL_COMMIT}:${TENTH_REPORTED_PATH}" | shasum -a 256 | awk '{print $1}')"
[[ "$tenth_file_hash" == "$TENTH_FILE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_TENTH_FILE_CONTENT_CHANGED"
  exit 13
}
tenth_line_hash="$(git show "${TENTH_HISTORICAL_COMMIT}:${TENTH_REPORTED_PATH}" | awk -v line="$TENTH_REPORTED_LINE" 'NR == line { printf "%s", $0 }' | shasum -a 256 | awk '{print $1}')"
[[ "$tenth_line_hash" == "$TENTH_LINE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_TENTH_LINE_CONTENT_CHANGED"
  exit 13
}
tenth_line_count="$(git show "${TENTH_HISTORICAL_COMMIT}:${TENTH_REPORTED_PATH}" | awk 'END { print NR }')"
[[ "$tenth_line_count" -ge "$TENTH_REPORTED_LINE" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_TENTH_REPORTED_LINE_MISSING"
  exit 16
}
if ! git cat-file -e "${ELEVENTH_HISTORICAL_COMMIT}^{commit}" 2>/dev/null; then
  git fetch --quiet --no-tags --depth=2 origin "$ELEVENTH_HISTORICAL_COMMIT" || {
    echo "NO_GO_SECRET_SCAN_RECONCILIATION_ELEVENTH_COMMIT_FETCH_FAILED"
    exit 11
  }
fi
git cat-file -e "${ELEVENTH_HISTORICAL_COMMIT}:${ELEVENTH_REPORTED_PATH}" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_ELEVENTH_REPORTED_BLOB_MISSING"
  exit 12
}
eleventh_file_hash="$(git show "${ELEVENTH_HISTORICAL_COMMIT}:${ELEVENTH_REPORTED_PATH}" | shasum -a 256 | awk '{print $1}')"
[[ "$eleventh_file_hash" == "$ELEVENTH_FILE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_ELEVENTH_FILE_CONTENT_CHANGED"
  exit 13
}
eleventh_line_hash="$(git show "${ELEVENTH_HISTORICAL_COMMIT}:${ELEVENTH_REPORTED_PATH}" | awk -v line="$ELEVENTH_REPORTED_LINE" 'NR == line { printf "%s", $0 }' | shasum -a 256 | awk '{print $1}')"
[[ "$eleventh_line_hash" == "$ELEVENTH_LINE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_ELEVENTH_LINE_CONTENT_CHANGED"
  exit 13
}
eleventh_line_count="$(git show "${ELEVENTH_HISTORICAL_COMMIT}:${ELEVENTH_REPORTED_PATH}" | awk 'END { print NR }')"
[[ "$eleventh_line_count" -ge "$ELEVENTH_REPORTED_LINE" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_ELEVENTH_REPORTED_LINE_MISSING"
  exit 16
}
if ! git cat-file -e "${TWELFTH_HISTORICAL_COMMIT}^{commit}" 2>/dev/null; then
  git fetch --quiet --no-tags --depth=2 origin "$TWELFTH_HISTORICAL_COMMIT" || {
    echo "NO_GO_SECRET_SCAN_RECONCILIATION_TWELFTH_COMMIT_FETCH_FAILED"
    exit 11
  }
fi
git cat-file -e "${TWELFTH_HISTORICAL_COMMIT}:${TWELFTH_REPORTED_PATH}" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_TWELFTH_REPORTED_BLOB_MISSING"
  exit 12
}
twelfth_file_hash="$(git show "${TWELFTH_HISTORICAL_COMMIT}:${TWELFTH_REPORTED_PATH}" | shasum -a 256 | awk '{print $1}')"
[[ "$twelfth_file_hash" == "$TWELFTH_FILE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_TWELFTH_FILE_CONTENT_CHANGED"
  exit 13
}
twelfth_line_hash="$(git show "${TWELFTH_HISTORICAL_COMMIT}:${TWELFTH_REPORTED_PATH}" | awk -v line="$TWELFTH_REPORTED_LINE" 'NR == line { printf "%s", $0 }' | shasum -a 256 | awk '{print $1}')"
[[ "$twelfth_line_hash" == "$TWELFTH_LINE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_TWELFTH_LINE_CONTENT_CHANGED"
  exit 13
}
twelfth_line_count="$(git show "${TWELFTH_HISTORICAL_COMMIT}:${TWELFTH_REPORTED_PATH}" | awk 'END { print NR }')"
[[ "$twelfth_line_count" -ge "$TWELFTH_REPORTED_LINE" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_TWELFTH_REPORTED_LINE_MISSING"
  exit 16
}
if ! git cat-file -e "${THIRTEENTH_HISTORICAL_COMMIT}^{commit}" 2>/dev/null; then
  git fetch --quiet --no-tags --depth=2 origin "$THIRTEENTH_HISTORICAL_COMMIT" || {
    echo "NO_GO_SECRET_SCAN_RECONCILIATION_THIRTEENTH_COMMIT_FETCH_FAILED"
    exit 11
  }
fi
git cat-file -e "${THIRTEENTH_HISTORICAL_COMMIT}:${THIRTEENTH_REPORTED_PATH}" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_THIRTEENTH_REPORTED_BLOB_MISSING"
  exit 12
}
thirteenth_file_hash="$(git show "${THIRTEENTH_HISTORICAL_COMMIT}:${THIRTEENTH_REPORTED_PATH}" | shasum -a 256 | awk '{print $1}')"
[[ "$thirteenth_file_hash" == "$THIRTEENTH_FILE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_THIRTEENTH_FILE_CONTENT_CHANGED"
  exit 13
}
thirteenth_line_hash="$(git show "${THIRTEENTH_HISTORICAL_COMMIT}:${THIRTEENTH_REPORTED_PATH}" | awk -v line="$THIRTEENTH_REPORTED_LINE" 'NR == line { printf "%s", $0 }' | shasum -a 256 | awk '{print $1}')"
[[ "$thirteenth_line_hash" == "$THIRTEENTH_LINE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_THIRTEENTH_LINE_CONTENT_CHANGED"
  exit 13
}
thirteenth_line_count="$(git show "${THIRTEENTH_HISTORICAL_COMMIT}:${THIRTEENTH_REPORTED_PATH}" | awk 'END { print NR }')"
[[ "$thirteenth_line_count" -ge "$THIRTEENTH_REPORTED_LINE" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_THIRTEENTH_REPORTED_LINE_MISSING"
  exit 16
}
if ! git cat-file -e "${FOURTEENTH_HISTORICAL_COMMIT}^{commit}" 2>/dev/null; then
  git fetch --quiet --no-tags --depth=2 origin "$FOURTEENTH_HISTORICAL_COMMIT" || {
    echo "NO_GO_SECRET_SCAN_RECONCILIATION_FOURTEENTH_COMMIT_FETCH_FAILED"
    exit 11
  }
fi
git cat-file -e "${FOURTEENTH_HISTORICAL_COMMIT}:${FOURTEENTH_REPORTED_PATH}" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_FOURTEENTH_REPORTED_BLOB_MISSING"
  exit 12
}
fourteenth_file_hash="$(git show "${FOURTEENTH_HISTORICAL_COMMIT}:${FOURTEENTH_REPORTED_PATH}" | shasum -a 256 | awk '{print $1}')"
[[ "$fourteenth_file_hash" == "$FOURTEENTH_FILE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_FOURTEENTH_FILE_CONTENT_CHANGED"
  exit 13
}
fourteenth_line_hash="$(git show "${FOURTEENTH_HISTORICAL_COMMIT}:${FOURTEENTH_REPORTED_PATH}" | awk -v line="$FOURTEENTH_REPORTED_LINE" 'NR == line { printf "%s", $0 }' | shasum -a 256 | awk '{print $1}')"
[[ "$fourteenth_line_hash" == "$FOURTEENTH_LINE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_FOURTEENTH_LINE_CONTENT_CHANGED"
  exit 13
}
fourteenth_line_count="$(git show "${FOURTEENTH_HISTORICAL_COMMIT}:${FOURTEENTH_REPORTED_PATH}" | awk 'END { print NR }')"
[[ "$fourteenth_line_count" -ge "$FOURTEENTH_REPORTED_LINE" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_FOURTEENTH_REPORTED_LINE_MISSING"
  exit 16
}
if ! git cat-file -e "${FIFTEENTH_HISTORICAL_COMMIT}^{commit}" 2>/dev/null; then
  git fetch --quiet --no-tags --depth=2 origin "$FIFTEENTH_HISTORICAL_COMMIT" || {
    echo "NO_GO_SECRET_SCAN_RECONCILIATION_FIFTEENTH_COMMIT_FETCH_FAILED"
    exit 11
  }
fi
git cat-file -e "${FIFTEENTH_HISTORICAL_COMMIT}:${FIFTEENTH_REPORTED_PATH}" || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_FIFTEENTH_REPORTED_BLOB_MISSING"
  exit 12
}
fifteenth_file_hash="$(git show "${FIFTEENTH_HISTORICAL_COMMIT}:${FIFTEENTH_REPORTED_PATH}" | shasum -a 256 | awk '{print $1}')"
[[ "$fifteenth_file_hash" == "$FIFTEENTH_FILE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_FIFTEENTH_FILE_CONTENT_CHANGED"
  exit 13
}
fifteenth_line_hash="$(git show "${FIFTEENTH_HISTORICAL_COMMIT}:${FIFTEENTH_REPORTED_PATH}" | awk -v line="$FIFTEENTH_REPORTED_LINE" 'NR == line { printf "%s", $0 }' | shasum -a 256 | awk '{print $1}')"
[[ "$fifteenth_line_hash" == "$FIFTEENTH_LINE_SHA256" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_FIFTEENTH_LINE_CONTENT_CHANGED"
  exit 13
}
fifteenth_line_count="$(git show "${FIFTEENTH_HISTORICAL_COMMIT}:${FIFTEENTH_REPORTED_PATH}" | awk 'END { print NR }')"
[[ "$fifteenth_line_count" -ge "$FIFTEENTH_REPORTED_LINE" ]] || {
  echo "NO_GO_SECRET_SCAN_RECONCILIATION_FIFTEENTH_REPORTED_LINE_MISSING"
  exit 16
}

if [[ "$MODE" == "contract" || "$MODE" == "check" ]]; then
  echo "EVA_CI_SECRET_SCAN_RECONCILIATION_CHECK_PASS"
  echo "FINGERPRINT:$FINGERPRINT"
  echo "SECOND_FINGERPRINT:$SECOND_FINGERPRINT"
  echo "THIRD_FINGERPRINT:$THIRD_FINGERPRINT"
  echo "FOURTH_FINGERPRINT:$FOURTH_FINGERPRINT"
  echo "FOURTH_PUBLIC_OPERATION_LABEL_SHA256:$fourth_line_hash"
  echo "FIFTH_FINGERPRINT:$FIFTH_FINGERPRINT"
  echo "FIFTH_FILE_SHA256:$fifth_file_hash"
  echo "FIFTH_SYNTHETIC_TEST_LINE_SHA256:$fifth_line_hash"
  echo "SIXTH_FINGERPRINT:$SIXTH_FINGERPRINT"
  echo "SIXTH_FILE_SHA256:$sixth_file_hash"
  echo "SIXTH_SYNTHETIC_TEST_LINE_SHA256:$sixth_line_hash"
  echo "SEVENTH_FINGERPRINT:$SEVENTH_FINGERPRINT"
  echo "SEVENTH_FILE_SHA256:$seventh_file_hash"
  echo "SEVENTH_SYNTHETIC_TEST_LINE_SHA256:$seventh_line_hash"
  echo "EIGHTH_FINGERPRINT:$EIGHTH_FINGERPRINT"
  echo "EIGHTH_FILE_SHA256:$eighth_file_hash"
  echo "EIGHTH_SYNTHETIC_TEST_LINE_SHA256:$eighth_line_hash"
  echo "NINTH_FINGERPRINT:$NINTH_FINGERPRINT"
  echo "NINTH_FILE_SHA256:$ninth_file_hash"
  echo "NINTH_SYNTHETIC_TEST_LINE_SHA256:$ninth_line_hash"
  echo "TENTH_FINGERPRINT:$TENTH_FINGERPRINT"
  echo "TENTH_FILE_SHA256:$tenth_file_hash"
  echo "TENTH_SYNTHETIC_TEST_LINE_SHA256:$tenth_line_hash"
  echo "ELEVENTH_FINGERPRINT:$ELEVENTH_FINGERPRINT"
  echo "ELEVENTH_FILE_SHA256:$eleventh_file_hash"
  echo "ELEVENTH_SYNTHETIC_TEST_LINE_SHA256:$eleventh_line_hash"
  echo "TWELFTH_FINGERPRINT:$TWELFTH_FINGERPRINT"
  echo "TWELFTH_FILE_SHA256:$twelfth_file_hash"
  echo "TWELFTH_SYNTHETIC_TEST_LINE_SHA256:$twelfth_line_hash"
  echo "THIRTEENTH_FINGERPRINT:$THIRTEENTH_FINGERPRINT"
  echo "THIRTEENTH_FILE_SHA256:$thirteenth_file_hash"
  echo "THIRTEENTH_SYNTHETIC_TEST_LINE_SHA256:$thirteenth_line_hash"
  echo "FOURTEENTH_FINGERPRINT:$FOURTEENTH_FINGERPRINT"
  echo "FOURTEENTH_FILE_SHA256:$fourteenth_file_hash"
  echo "FOURTEENTH_SYNTHETIC_TEST_LINE_SHA256:$fourteenth_line_hash"
  echo "FIFTEENTH_FINGERPRINT:$FIFTEENTH_FINGERPRINT"
  echo "FIFTEENTH_FILE_SHA256:$fifteenth_file_hash"
  echo "FIFTEENTH_SYNTHETIC_TEST_LINE_SHA256:$fifteenth_line_hash"
  echo "HISTORICAL_BLOB_UNCHANGED:$commit_blob"
  echo "HISTORICAL_LINE_COUNT:$historical_line_count"
  exit 0
fi

if [[ "$MODE" == "verify" ]]; then
  command -v docker >/dev/null 2>&1 || {
    echo "NO_GO_SECRET_SCAN_RECONCILIATION_DOCKER_MISSING"
    exit 17
  }

  docker run --rm \
    --volume "$ROOT:/repo:ro" \
    --volume "$GIT_COMMON_DIR:$GIT_COMMON_DIR:ro" \
    "$GITLEAKS_IMAGE" \
    git --redact=100 --verbose --log-opts="${PARENT_COMMIT}..${HISTORICAL_COMMIT}" /repo

  docker run --rm \
    --volume "$ROOT:/repo:ro" \
    --volume "$GIT_COMMON_DIR:$GIT_COMMON_DIR:ro" \
    "$GITLEAKS_IMAGE" \
    git --redact=100 --verbose --log-opts="${FOURTH_HISTORICAL_COMMIT}^..${FOURTH_HISTORICAL_COMMIT}" /repo

  docker run --rm \
    --volume "$ROOT:/repo:ro" \
    --volume "$GIT_COMMON_DIR:$GIT_COMMON_DIR:ro" \
    "$GITLEAKS_IMAGE" \
    git --redact=100 --verbose --log-opts="${FIFTH_HISTORICAL_COMMIT}^..${FIFTH_HISTORICAL_COMMIT}" /repo

  docker run --rm \
    --volume "$ROOT:/repo:ro" \
    --volume "$GIT_COMMON_DIR:$GIT_COMMON_DIR:ro" \
    "$GITLEAKS_IMAGE" \
    git --redact=100 --verbose --log-opts="${SIXTH_HISTORICAL_COMMIT}^..${SIXTH_HISTORICAL_COMMIT}" /repo

  docker run --rm \
    --volume "$ROOT:/repo:ro" \
    --volume "$GIT_COMMON_DIR:$GIT_COMMON_DIR:ro" \
    "$GITLEAKS_IMAGE" \
    git --redact=100 --verbose --log-opts="${SEVENTH_HISTORICAL_COMMIT}^..${SEVENTH_HISTORICAL_COMMIT}" /repo

  docker run --rm     --volume "$ROOT:/repo:ro"     --volume "$GIT_COMMON_DIR:$GIT_COMMON_DIR:ro"     "$GITLEAKS_IMAGE"     git --redact=100 --verbose --log-opts="${EIGHTH_HISTORICAL_COMMIT}^..${EIGHTH_HISTORICAL_COMMIT}" /repo

  docker run --rm     --volume "$ROOT:/repo:ro"     --volume "$GIT_COMMON_DIR:$GIT_COMMON_DIR:ro"     "$GITLEAKS_IMAGE"     git --redact=100 --verbose --log-opts="${NINTH_HISTORICAL_COMMIT}^..${NINTH_HISTORICAL_COMMIT}" /repo

  docker run --rm     --volume "$ROOT:/repo:ro"     --volume "$GIT_COMMON_DIR:$GIT_COMMON_DIR:ro"     "$GITLEAKS_IMAGE"     git --redact=100 --verbose --log-opts="${TENTH_HISTORICAL_COMMIT}^..${TENTH_HISTORICAL_COMMIT}" /repo

  docker run --rm     --volume "$ROOT:/repo:ro"     --volume "$GIT_COMMON_DIR:$GIT_COMMON_DIR:ro"     "$GITLEAKS_IMAGE"     git --redact=100 --verbose --log-opts="${ELEVENTH_HISTORICAL_COMMIT}^..${ELEVENTH_HISTORICAL_COMMIT}" /repo
  docker run --rm     --volume "$ROOT:/repo:ro"     --volume "$GIT_COMMON_DIR:$GIT_COMMON_DIR:ro"     "$GITLEAKS_IMAGE"     git --redact=100 --verbose --log-opts="${TWELFTH_HISTORICAL_COMMIT}^..${TWELFTH_HISTORICAL_COMMIT}" /repo
  docker run --rm     --volume "$ROOT:/repo:ro"     --volume "$GIT_COMMON_DIR:$GIT_COMMON_DIR:ro"     "$GITLEAKS_IMAGE"     git --redact=100 --verbose --log-opts="${THIRTEENTH_HISTORICAL_COMMIT}^..${THIRTEENTH_HISTORICAL_COMMIT}" /repo
  docker run --rm     --volume "$ROOT:/repo:ro"     --volume "$GIT_COMMON_DIR:$GIT_COMMON_DIR:ro"     "$GITLEAKS_IMAGE"     git --redact=100 --verbose --log-opts="${FOURTEENTH_HISTORICAL_COMMIT}^..${FOURTEENTH_HISTORICAL_COMMIT}" /repo
  docker run --rm     --volume "$ROOT:/repo:ro"     --volume "$GIT_COMMON_DIR:$GIT_COMMON_DIR:ro"     "$GITLEAKS_IMAGE"     git --redact=100 --verbose --log-opts="${FIFTEENTH_HISTORICAL_COMMIT}^..${FIFTEENTH_HISTORICAL_COMMIT}" /repo

  echo "EVA_CI_SECRET_SCAN_HISTORICAL_TRIGGER_NO_LONGER_REPRODUCES"
  exit 0
fi

echo "usage: $0 contract|check|verify"
exit 64
