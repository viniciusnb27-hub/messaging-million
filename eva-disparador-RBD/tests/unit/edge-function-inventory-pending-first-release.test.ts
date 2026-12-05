import { describe, expect, it } from "vitest";
import { pendingFirstReleaseFunctions } from "../../scripts/lib/edge-function-inventory.mjs";

describe("Edge Functions awaiting their first release", () => {
  const packageDoc = {
    domains: {
      released_domain: { state: "PACKAGED", edgeFunctions: ["asaas-webhook", "shared-fn"] },
      candidate_domain: {
        state: "CANDIDATE_REQUIRES_CERTIFICATION",
        edgeFunctions: ["chip-pipeline", "shared-fn"],
      },
      another_candidate: {
        state: "CANDIDATE_REQUIRES_CERTIFICATION",
        edgeFunctions: ["chip-pipeline"],
      },
    },
  };

  it("lists only Functions packaged exclusively by certification candidates", () => {
    expect(pendingFirstReleaseFunctions(packageDoc)).toEqual(["chip-pipeline"]);
  });

  it("keeps a Function released by any domain out of the pending list", () => {
    expect(pendingFirstReleaseFunctions(packageDoc)).not.toContain("shared-fn");
    expect(pendingFirstReleaseFunctions(packageDoc)).not.toContain("asaas-webhook");
  });

  it("returns an empty list for a package without domains", () => {
    expect(pendingFirstReleaseFunctions({})).toEqual([]);
    expect(pendingFirstReleaseFunctions(undefined)).toEqual([]);
  });
});
