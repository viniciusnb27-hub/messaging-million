#!/usr/bin/env bash
set -euo pipefail

BASE_REF="${EVA_V11_BASE_REF:-agent/eva-v11-precompiled-foundation}"
ROOT="${EVA_V11_WORKTREE_ROOT:-$(cd .. && pwd)/eva-v11-worktrees}"

mkdir -p "$ROOT"

declare -a LANES=(
  "orchestrator:agent/v11-orchestrator"
  "db:agent/v11-db"
  "queue:agent/v11-queue"
  "sales:agent/v11-sales"
  "governance:agent/v11-governance"
  "finance:agent/v11-finance"
  "franchise:agent/v11-franchise"
  "bi:agent/v11-bi"
  "ui:agent/v11-ui"
)

if [[ -n "$(git status --porcelain)" ]]; then
  echo "Refusing to bootstrap from a dirty checkout. Preserve current changes first." >&2
  exit 2
fi

git fetch origin --prune

git rev-parse --verify "$BASE_REF" >/dev/null 2>&1 || {
  git branch "$BASE_REF" "origin/$BASE_REF" 2>/dev/null || true
}

for item in "${LANES[@]}"; do
  lane="${item%%:*}"
  branch="${item#*:}"
  path="$ROOT/$lane"

  if [[ -e "$path/.git" || -f "$path/.git" ]]; then
    echo "SKIP existing worktree $path"
    continue
  fi

  if git show-ref --verify --quiet "refs/heads/$branch"; then
    git worktree add "$path" "$branch"
  else
    git worktree add -b "$branch" "$path" "$BASE_REF"
  fi
  echo "READY $lane -> $path ($branch)"
done

cat <<EOF

EVA V11 worktrees ready under:
$ROOT

Suggested models:
  orchestrator  SOL high
  db            SOL max
  queue         SOL high
  sales         TERRA high
  governance    TERRA medium/high
  finance       SOL high
  franchise     TERRA high
  bi            TERRA medium/high
  ui            LUNA medium

Do not point any agent at the production-serving checkout.
EOF
