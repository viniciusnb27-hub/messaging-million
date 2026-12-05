#!/usr/bin/env bash
set -Eeuo pipefail

# Shared release-head guard for PR156. The historical prep path remains the
# default authority. The post-squash path is deliberately opt-in and is only
# a content-equivalence accommodation; it must never be used as same-SHA
# certification.

EVA_PR156_EXPECTED_BRANCH="prep/eva-full-eden-under10-20260818"
EVA_PR156_EXPECTED_REMOTE_REF="origin/$EVA_PR156_EXPECTED_BRANCH"
EVA_PR156_MAIN_REF="origin/main"
EVA_PR156_SEALED_IMPLEMENTATION_SHA="8ffec7a1c84aba5fdf89306a80b6c6a985e361ed"
EVA_PR156_SEALED_EVIDENCE_HEAD_SHA="c6405d508ed37e20dcc5a6ea1a9ad6991600f5ac"
EVA_PR156_SEALED_EVIDENCE_TREE="af951bb9130acffb7fab8e371bfc50b99524c253"
EVA_PR156_SEALED_RELEASE_SHA="ab05959f4ec3aae5074d086d3be9a4efa6f1138b"
# PR #158 is the only approved forward-fix head that may host the historical
# PR156 preparation path.  Keep this as a SHA (rather than an ancestry rule)
# so a later, unrelated main commit must receive its own explicit review.
EVA_PR156_APPROVED_POST_SQUASH_MAIN_SHA="d8a5eb9b88fdac18497e9b5c9bd4e4c35e651541"
# Same-SHA recertification after the squash is allowed only on this explicit
# remote PR head.  A local branch name, a local commit with identical paths,
# or a newer main commit is not a substitute for this remote authority.
EVA_PR156_EXPECTED_CERTIFICATION_REMOTE_REF="refs/remotes/origin/codex/pr156-ipv4-ephemeral-link-20260820"
EVA_PR156_EXPECTED_CERTIFICATION_SOURCE_REF="refs/heads/codex/pr156-ipv4-ephemeral-link-20260820"
EVA_PR156_CERTIFICATION_REMOTE_REF="${EVA_PR156_CERTIFICATION_REMOTE_REF:-$EVA_PR156_EXPECTED_CERTIFICATION_REMOTE_REF}"
EVA_PR156_RELEASE_TARGET_SHA="${EVA_PR156_RELEASE_TARGET_SHA:-}"

EVA_PR156_HEAD_MODE=""
EVA_PR156_CONTENT_EQUIVALENT_TO=""
EVA_PR156_GIT_SHA_CERTIFICATION=""
EVA_PR156_HEAD_SHA=""
EVA_PR156_HEAD_BRANCH=""
EVA_PR156_RELEASE_TARGET_TREE=""
EVA_PR156_CERTIFICATION_REMOTE_PR_HEAD_SHA=""

eva_pr156_release_head_guard_fail() {
  echo "$1" >&2
  return 2
}

eva_pr156_release_head_guard_validate_evidence_delta() {
  local changed path

  # The only permitted difference between the tested implementation and the
  # sealed evidence head is evidence bookkeeping. If either historical commit
  # is unavailable, fail closed instead of guessing equivalence.
  changed="$(git diff --name-only "$EVA_PR156_SEALED_IMPLEMENTATION_SHA" "$EVA_PR156_SEALED_EVIDENCE_HEAD_SHA" 2>/dev/null || true)"
  [[ -n "$changed" ]] ||
    eva_pr156_release_head_guard_fail \
      "NO_GO_PR156_POST_SQUASH_IMPLEMENTATION_DIFF_UNAVAILABLE from=$EVA_PR156_SEALED_IMPLEMENTATION_SHA to=$EVA_PR156_SEALED_EVIDENCE_HEAD_SHA"
  while IFS= read -r path; do
    [[ -z "$path" || "$path" == docs/eden/evidence/* ]] ||
      eva_pr156_release_head_guard_fail \
        "NO_GO_PR156_POST_SQUASH_IMPLEMENTATION_DIFF_NOT_EVIDENCE_ONLY path=$path"
  done <<< "$changed"
}

eva_pr156_release_head_guard_validate_certification_delta() {
  local changed path

  changed="$(git diff --name-only "$EVA_PR156_APPROVED_POST_SQUASH_MAIN_SHA" "$EVA_PR156_CERTIFICATION_REMOTE_PR_HEAD_SHA" 2>/dev/null || true)"
  [[ -n "$changed" ]] ||
    eva_pr156_release_head_guard_fail \
      "NO_GO_PR156_CERTIFICATION_REMOTE_PR_DELTA_UNAVAILABLE base=$EVA_PR156_APPROVED_POST_SQUASH_MAIN_SHA head=$EVA_PR156_CERTIFICATION_REMOTE_PR_HEAD_SHA"

  while IFS= read -r path; do
    case "$path" in
      scripts/eden/eva-pr156-release-head-guard.sh|\
      scripts/eden/eva-pr156-remaining-only.sh|\
      scripts/eden/run-pr156-reconciled-migration-release.sh|\
      tests/unit/eva-pr156-post-squash-release-guard.test.ts|\
      tests/unit/eva-pr156-reconciled-migration-release.test.sh|\
      tests/unit/eva-pr156-remaining-post-squash-guard.test.sh) ;;
      *) eva_pr156_release_head_guard_fail \
        "NO_GO_PR156_CERTIFICATION_REMOTE_PR_DELTA_NOT_ALLOWED path=$path" ;;
    esac
  done <<< "$changed"
}

eva_pr156_release_head_guard_require_preparation_target() {
  EVA_PR156_HEAD_SHA="$(git rev-parse HEAD)"
  EVA_PR156_HEAD_BRANCH="$(git branch --show-current)"

  local target_sha main_sha target_tree sealed_tree
  target_sha="${EVA_PR156_RELEASE_TARGET_SHA:-}"
  main_sha="$(git rev-parse "$EVA_PR156_MAIN_REF" 2>/dev/null || true)"
  [[ -n "$target_sha" ]] ||
    eva_pr156_release_head_guard_fail "NO_GO_PR156_POST_SQUASH_RELEASE_TARGET_MISSING"
  [[ "$target_sha" == "$EVA_PR156_SEALED_RELEASE_SHA" ]] ||
    eva_pr156_release_head_guard_fail \
      "NO_GO_PR156_POST_SQUASH_RELEASE_TARGET_UNEXPECTED target=$target_sha expected=$EVA_PR156_SEALED_RELEASE_SHA"
  [[ -n "$main_sha" ]] ||
    eva_pr156_release_head_guard_fail "NO_GO_PR156_POST_SQUASH_MAIN_REF_MISSING ref=$EVA_PR156_MAIN_REF"
  # A newer helper checkout is accepted only while remote main is the single
  # reviewed post-squash forward-fix head.  Do not replace this exact equality
  # with an ancestry check: that would let arbitrary later main commits inherit
  # the historical equivalence.
  [[ "$main_sha" == "$EVA_PR156_APPROVED_POST_SQUASH_MAIN_SHA" ]] ||
    eva_pr156_release_head_guard_fail \
      "NO_GO_PR156_POST_SQUASH_MAIN_NOT_APPROVED_FORWARD_FIX main=$main_sha approved=$EVA_PR156_APPROVED_POST_SQUASH_MAIN_SHA target=$target_sha"
  git merge-base --is-ancestor "$target_sha" "$main_sha" ||
    eva_pr156_release_head_guard_fail \
      "NO_GO_PR156_POST_SQUASH_APPROVED_MAIN_NOT_DESCENDANT main=$main_sha target=$target_sha"
  git merge-base --is-ancestor "$target_sha" "$EVA_PR156_HEAD_SHA" ||
    eva_pr156_release_head_guard_fail \
      "NO_GO_PR156_POST_SQUASH_HELPER_CHECKOUT_NOT_DESCENDANT target=$target_sha helperHead=$EVA_PR156_HEAD_SHA"
  git merge-base --is-ancestor "$main_sha" "$EVA_PR156_HEAD_SHA" ||
    eva_pr156_release_head_guard_fail \
      "NO_GO_PR156_POST_SQUASH_HELPER_CHECKOUT_NOT_CURRENT_MAIN main=$main_sha helperHead=$EVA_PR156_HEAD_SHA"

  target_tree="$(git rev-parse "$target_sha^{tree}" 2>/dev/null || true)"
  sealed_tree="$(git rev-parse "$EVA_PR156_SEALED_EVIDENCE_HEAD_SHA^{tree}" 2>/dev/null || true)"
  [[ -n "$target_tree" && -n "$sealed_tree" && "$sealed_tree" == "$EVA_PR156_SEALED_EVIDENCE_TREE" && "$target_tree" == "$sealed_tree" ]] ||
    eva_pr156_release_head_guard_fail \
      "NO_GO_PR156_POST_SQUASH_TARGET_TREE_MISMATCH targetTree=${target_tree:-MISSING} sealedTree=${sealed_tree:-MISSING} expectedTree=$EVA_PR156_SEALED_EVIDENCE_TREE"

  eva_pr156_release_head_guard_validate_evidence_delta

  EVA_PR156_RELEASE_TARGET_TREE="$target_tree"
  EVA_PR156_HEAD_MODE="POST_SQUASH_CONTENT_EQUIVALENT"
  EVA_PR156_CONTENT_EQUIVALENT_TO="$EVA_PR156_SEALED_IMPLEMENTATION_SHA"
  EVA_PR156_GIT_SHA_CERTIFICATION="NOT_CLAIMED"
  return 0
}

eva_pr156_release_head_guard_require_exact_remote_pr_head() {
  eva_pr156_release_head_guard_require_preparation_target

  [[ "$EVA_PR156_CERTIFICATION_REMOTE_REF" == "$EVA_PR156_EXPECTED_CERTIFICATION_REMOTE_REF" ]] ||
    eva_pr156_release_head_guard_fail \
      "NO_GO_PR156_CERTIFICATION_REMOTE_REF_UNEXPECTED ref=$EVA_PR156_CERTIFICATION_REMOTE_REF expected=$EVA_PR156_EXPECTED_CERTIFICATION_REMOTE_REF"
  git fetch --quiet --no-tags origin \
    "$EVA_PR156_EXPECTED_CERTIFICATION_SOURCE_REF:$EVA_PR156_EXPECTED_CERTIFICATION_REMOTE_REF" ||
    eva_pr156_release_head_guard_fail \
      "NO_GO_PR156_CERTIFICATION_REMOTE_REF_FETCH_FAILED ref=$EVA_PR156_EXPECTED_CERTIFICATION_SOURCE_REF"

  EVA_PR156_CERTIFICATION_REMOTE_PR_HEAD_SHA="$(git rev-parse "$EVA_PR156_CERTIFICATION_REMOTE_REF" 2>/dev/null || true)"
  [[ -n "$EVA_PR156_CERTIFICATION_REMOTE_PR_HEAD_SHA" ]] ||
    eva_pr156_release_head_guard_fail \
      "NO_GO_PR156_CERTIFICATION_REMOTE_REF_MISSING ref=$EVA_PR156_CERTIFICATION_REMOTE_REF"
  [[ "$EVA_PR156_HEAD_SHA" == "$EVA_PR156_CERTIFICATION_REMOTE_PR_HEAD_SHA" ]] ||
    eva_pr156_release_head_guard_fail \
      "NO_GO_PR156_CERTIFICATION_LOCAL_HEAD_NOT_REMOTE_PR_HEAD head=$EVA_PR156_HEAD_SHA remoteHead=$EVA_PR156_CERTIFICATION_REMOTE_PR_HEAD_SHA ref=$EVA_PR156_CERTIFICATION_REMOTE_REF"
  git merge-base --is-ancestor "$EVA_PR156_APPROVED_POST_SQUASH_MAIN_SHA" "$EVA_PR156_CERTIFICATION_REMOTE_PR_HEAD_SHA" ||
    eva_pr156_release_head_guard_fail \
      "NO_GO_PR156_CERTIFICATION_REMOTE_PR_NOT_DESCENDANT remoteHead=$EVA_PR156_CERTIFICATION_REMOTE_PR_HEAD_SHA approvedMain=$EVA_PR156_APPROVED_POST_SQUASH_MAIN_SHA"

  eva_pr156_release_head_guard_validate_certification_delta

  EVA_PR156_HEAD_MODE="POST_SQUASH_EXACT_REMOTE_PR_HEAD"
  EVA_PR156_CONTENT_EQUIVALENT_TO="$EVA_PR156_SEALED_IMPLEMENTATION_SHA"
  EVA_PR156_GIT_SHA_CERTIFICATION="EXACT_REMOTE_PR_HEAD"
  return 0
}

eva_pr156_release_head_guard_require_current() {
  if [[ "${POST_SQUASH_CONTENT_EQUIVALENT:-0}" == "1" ]]; then
    eva_pr156_release_head_guard_require_exact_remote_pr_head
    return 0
  fi

  EVA_PR156_HEAD_SHA="$(git rev-parse HEAD)"
  EVA_PR156_HEAD_BRANCH="$(git branch --show-current)"

  local prep_sha
  prep_sha="$(git rev-parse "$EVA_PR156_EXPECTED_REMOTE_REF" 2>/dev/null || true)"

  # Preserve the original prep behavior byte-for-byte: the named prep branch
  # is accepted as before, and a detached/non-prep checkout is accepted only
  # when it points at the current prep remote head.
  if [[ "$EVA_PR156_HEAD_BRANCH" == "$EVA_PR156_EXPECTED_BRANCH" || ( -n "$prep_sha" && "$EVA_PR156_HEAD_SHA" == "$prep_sha" ) ]]; then
    EVA_PR156_HEAD_MODE="PREP_EXACT"
    EVA_PR156_CONTENT_EQUIVALENT_TO=""
    EVA_PR156_GIT_SHA_CERTIFICATION=""
    return 0
  fi

  eva_pr156_release_head_guard_fail \
    "NO_GO_PR156_WRONG_REF branch=${EVA_PR156_HEAD_BRANCH:-DETACHED} head=$EVA_PR156_HEAD_SHA expectedRemote=${prep_sha:-MISSING}"

}

eva_pr156_release_head_guard_emit_record() {
  [[ -n "$EVA_PR156_HEAD_MODE" ]] || eva_pr156_release_head_guard_require_current
  echo "RELEASE_HEAD_MODE=$EVA_PR156_HEAD_MODE"
  if [[ "$EVA_PR156_HEAD_MODE" == "POST_SQUASH_EXACT_REMOTE_PR_HEAD" ]]; then
    # Keep both machine-friendly shell names and the exact Eden record keys.
    echo "RELEASE_TARGET_SHA=$EVA_PR156_RELEASE_TARGET_SHA"
    echo "CONTENT_EQUIVALENT_TO=$EVA_PR156_CONTENT_EQUIVALENT_TO"
    echo "GIT_SHA_CERTIFICATION=$EVA_PR156_GIT_SHA_CERTIFICATION"
    echo "CERTIFICATION_REMOTE_REF=$EVA_PR156_CERTIFICATION_REMOTE_REF"
    echo "CERTIFICATION_REMOTE_PR_HEAD_SHA=$EVA_PR156_CERTIFICATION_REMOTE_PR_HEAD_SHA"
    echo "releaseTargetSha=$EVA_PR156_RELEASE_TARGET_SHA"
    echo "contentEquivalentTo=$EVA_PR156_CONTENT_EQUIVALENT_TO"
    echo "gitShaCertification=$EVA_PR156_GIT_SHA_CERTIFICATION"
    echo "certificationRemoteRef=$EVA_PR156_CERTIFICATION_REMOTE_REF"
    echo "certificationRemotePrHeadSha=$EVA_PR156_CERTIFICATION_REMOTE_PR_HEAD_SHA"
  fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  eva_pr156_release_head_guard_require_current
  eva_pr156_release_head_guard_emit_record
fi
