import { existsSync, readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const manifestPath = "docs/eden/specs/eva-mobimedical-plan-control-edge-release-20260908.json";
const manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
const backend = JSON.parse(
  readFileSync("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json", "utf8"),
);

describe("MobiMedical plan control release contract", () => {
  it("declares exactly the two reviewed Edge Functions without effects", () => {
    expect(manifest.domains.mobimedical_plans.edgeFunctions).toEqual([
      "process-message",
      "eva-finance-mobimedical-plan-offers",
    ]);
    expect(manifest.externalEffects).toBe(false);
    expect(manifest.productionMutationAuthorized).toBe(false);
    expect(manifest.applyPolicy.pruningRemoteFunctionsForbidden).toBe(true);
    for (const name of manifest.domains.mobimedical_plans.edgeFunctions) {
      expect(existsSync(`supabase/functions/${name}/index.ts`)).toBe(true);
    }
  });

  it("selects only the dedicated manifest and declares its one forward migration", () => {
    expect(backend.domains.mobimedical_plan_control_20260908.migrationsPrefix).toEqual([
      "20260908033946",
    ]);
    expect(backend.domains.mobimedical_plan_control_20260908.edgeFunctions).toEqual([
      "eva-finance-mobimedical-plan-offers",
    ]);
    expect(backend.domains.governed_voice_reply_renderer.edgeFunctions).toContain(
      "process-message",
    );
    const workflow = readFileSync(".github/workflows/deploy-production.yml", "utf8");
    expect(workflow).toContain("mobimedical_plans_20260908");
    expect(workflow).toContain(manifestPath);
    expect(workflow).toContain("edge_manifest=$BACKEND_MANIFEST");
  });
});
