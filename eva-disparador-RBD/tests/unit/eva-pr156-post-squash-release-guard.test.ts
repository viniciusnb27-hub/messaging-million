import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFileSync(resolve(process.cwd(), path), "utf8");

describe("PR156 post-squash release guard", () => {
  it("keeps preparation target validation separate from the newer helper checkout", () => {
    const guard = read("scripts/eden/eva-pr156-release-head-guard.sh");
    expect(guard).toContain(
      'EVA_PR156_SEALED_RELEASE_SHA="ab05959f4ec3aae5074d086d3be9a4efa6f1138b"',
    );
    expect(guard).toContain(
      'EVA_PR156_APPROVED_POST_SQUASH_MAIN_SHA="d8a5eb9b88fdac18497e9b5c9bd4e4c35e651541"',
    );
    expect(guard).toContain(
      'EVA_PR156_EXPECTED_CERTIFICATION_REMOTE_REF="refs/remotes/origin/codex/pr156-ipv4-ephemeral-link-20260820"',
    );
    expect(guard).toContain(
      'EVA_PR156_SEALED_EVIDENCE_HEAD_SHA="c6405d508ed37e20dcc5a6ea1a9ad6991600f5ac"',
    );
    expect(guard).toContain(
      'EVA_PR156_SEALED_EVIDENCE_TREE="af951bb9130acffb7fab8e371bfc50b99524c253"',
    );
    expect(guard).toContain("eva_pr156_release_head_guard_require_preparation_target");
    expect(guard).toContain('[[ "$main_sha" == "$EVA_PR156_APPROVED_POST_SQUASH_MAIN_SHA" ]]');
    expect(guard).toContain('git merge-base --is-ancestor "$target_sha" "$main_sha"');
    expect(guard).not.toContain('git merge-base --is-ancestor "$target_sha" "$main_sha" || true');
    expect(guard).toContain('git merge-base --is-ancestor "$target_sha" "$EVA_PR156_HEAD_SHA"');
    expect(guard).toContain('git merge-base --is-ancestor "$main_sha" "$EVA_PR156_HEAD_SHA"');
    expect(guard).toContain("git fetch --quiet --no-tags origin");
    expect(guard).toContain(
      '"$EVA_PR156_EXPECTED_CERTIFICATION_SOURCE_REF:$EVA_PR156_EXPECTED_CERTIFICATION_REMOTE_REF"',
    );
    expect(guard).toContain("NO_GO_PR156_CERTIFICATION_LOCAL_HEAD_NOT_REMOTE_PR_HEAD");
    expect(guard).toContain("NO_GO_PR156_CERTIFICATION_REMOTE_PR_DELTA_NOT_ALLOWED");
    expect(guard).toContain(
      'git diff --name-only "$EVA_PR156_SEALED_IMPLEMENTATION_SHA" "$EVA_PR156_SEALED_EVIDENCE_HEAD_SHA"',
    );
    expect(guard).toContain('"$path" == docs/eden/evidence/*');
    expect(guard).toContain("gitShaCertification=$EVA_PR156_GIT_SHA_CERTIFICATION");
    expect(guard).toContain('EVA_PR156_GIT_SHA_CERTIFICATION="EXACT_REMOTE_PR_HEAD"');
  });

  it("keeps the wrapper preparation-only and effect-free", () => {
    const wrapper = read("scripts/eden/eva-pr156-post-squash-preparation-only.sh");
    expect(wrapper).toContain("export POST_SQUASH_CONTENT_EQUIVALENT=1");
    expect(wrapper).toContain("eva_pr156_release_head_guard_require_preparation_target");
    expect(wrapper).toContain("PREPARATION_ONLY=true");
    expect(wrapper).toContain("productionMutation=false");
    expect(wrapper).toContain("externalEffects=false");
    expect(wrapper).not.toMatch(/\b(?:supabase|ssh|docker|curl)\b/);
  });

  it("requires production deployment to target the exact current main head", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain('main_sha="$(git rev-parse origin/main)"');
    expect(workflow).toContain('test "$RELEASE_SHA" = "$main_sha"');
    expect(workflow).toContain('test "$(git rev-parse HEAD)" = "$main_sha"');
    expect(workflow).not.toContain('git merge-base --is-ancestor "$RELEASE_SHA" origin/main');
    expect(workflow).not.toContain('eva-pr156-post-squash-preparation-only.sh "$RELEASE_SHA"');
  });

  it("keeps scheduler credential rotation explicit and outbound campaigns disabled", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain("rotate_scheduler_secret:");
    expect(workflow).toContain("default: false");
    expect(workflow).toContain("Rotate and synchronize scheduler service credential");
    expect(workflow).toContain("if: inputs.rotate_scheduler_secret");
    expect(workflow).toContain("supabase projects api-keys --project-ref");
    expect(workflow).toContain("SUPABASE_SERVICE_ROLE_KEY=");
    expect(workflow).toContain("OUTBOUND_MESSAGES_ENABLED=");
    expect(workflow).toContain('print "OUTBOUND_MESSAGES_ENABLED=false"');
    expect(workflow).toContain("::add-mask::$service_role_key");
  });
});
