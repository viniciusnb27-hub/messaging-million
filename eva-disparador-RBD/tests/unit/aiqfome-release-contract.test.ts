import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFileSync(path, "utf8");
const path = "docs/eden/specs/eva-aiqfome-catalog-status-edge-release-20261003.json";

describe("scoped Aiqfome release gates", () => {
  it("deploys only the status Function without migrations or preauthorized effects", () => {
    const manifest = JSON.parse(read(path));
    expect(
      Object.values(manifest.domains as Record<string, { edgeFunctions: string[] }>).flatMap(
        (domain) => domain.edgeFunctions,
      ),
    ).toEqual(["aiqfome-integration-status"]);
    expect(manifest.externalEffects).toBe(false);
    expect(manifest.productionMutationAuthorized).toBe(false);
    expect(manifest.applyPolicy.pruningRemoteFunctionsForbidden).toBe(true);
    expect(manifest.applyPolicy.providerActivationForbidden).toBe(true);
    expect(read(path)).not.toContain("migrationsPrefix");
  });

  it("requires current main and successful push certification before scoped deployment", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain("aiqfome_catalog_status_20261003) ;;");
    expect(workflow).toContain(`BACKEND_MANIFEST=${path}`);
    expect(workflow).toContain('test "$RELEASE_SHA" = "$main_sha"');
    expect(workflow).toContain("Require successful main certification for Aiqfome");
    expect(workflow).toContain('-f head_sha="$RELEASE_SHA" -f branch=main -f event=push');
    expect(workflow).toContain('.status == "completed" and .conclusion == "success"');
    for (const name of [
      "APPLY_MIGRATIONS",
      "PREVIEW_MIGRATIONS",
      "DEPLOY_APPLICATION",
      "MUTATE_RUNTIME_ENVIRONMENT",
      "ROTATE_SCHEDULER_SECRET",
      "RETIRE_PRIVATE_LLM",
      "CONFIGURE_CLINIC_RETURN",
    ])
      expect(workflow).toContain(`test "$${name}" = false`);
    expect(workflow).toContain('test "$DEPLOY_EDGE_FUNCTIONS" = true');
    expect(workflow).toContain('test "$HOST_CONFIRMATION" = AIQFOME_HOST_STAGED_TIMER_DISABLED');
    expect(workflow).toContain('test "$HOST_SECRET_SHA256" = "$actual_secret_sha256"');
  });

  it("certifies the offline package from a clean exact-main commit without credentials", () => {
    const workflow = read(".github/workflows/package-aiqfome-host.yml");
    expect(workflow).toContain('test "$(git rev-parse origin/main)" = "$RELEASE_SHA"');
    expect(workflow).toContain('test -z "$(git status --porcelain --untracked-files=all)"');
    expect(workflow).toContain(
      "PYTHONDONTWRITEBYTECODE=1 python3 scripts/aiqfome/test-nightly-canary.py",
    );
    expect(workflow).toContain("bash scripts/aiqfome/package-nightly-release.sh");
    expect(workflow).not.toContain("secrets.");
  });
});
