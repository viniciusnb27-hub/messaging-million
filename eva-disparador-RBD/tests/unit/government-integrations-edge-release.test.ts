import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("government integrations scoped Edge release", () => {
  it("deploys only the two reviewed functions and keeps effects disabled", async () => {
    const manifest = JSON.parse(
      await read("docs/eden/specs/eva-gov-integrations-edge-release-20260830.json"),
    );
    const functions = Object.values(manifest.domains).flatMap(
      (domain) => (domain as { edgeFunctions?: string[] }).edgeFunctions ?? [],
    );

    expect(functions.sort()).toEqual(["eva-public-data", "integration-readiness"]);
    expect(manifest.externalEffects).toBe(false);
    expect(manifest.productionMutationAuthorized).toBe(false);
    expect(manifest.applyPolicy.pruningRemoteFunctionsForbidden).toBe(true);
  });

  it("makes the least-privilege manifest an explicit production input", async () => {
    const workflow = await read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain("edge_manifest:");
    expect(workflow).toContain("gov_integrations");
    expect(workflow).toContain("eva-gov-integrations-edge-release-20260830.json");
    expect(workflow).toContain("edge_manifest=$BACKEND_MANIFEST");
  });
});
