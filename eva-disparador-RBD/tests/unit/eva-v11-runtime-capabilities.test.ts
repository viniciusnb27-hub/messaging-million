import { describe, expect, it } from "vitest";
import { hasEvaV11Capability, type EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";

function runtime(roles: string[], capabilities: string[] = []): EvaV11RuntimeContext {
  return {
    userId: "synthetic-user",
    empresaId: "synthetic-company",
    roles,
    positionKeys: [],
    capabilities,
    businessUnitIds: [],
    primaryBusinessUnitId: null,
    featureFlags: {},
  };
}

describe("EVA V11 role-derived Academy capabilities", () => {
  it("exposes Academy administration to the C-Level role without singleton wildcard", () => {
    const context = runtime(["c_level"]);
    expect(hasEvaV11Capability(context, "academy.content.propose")).toBe(true);
    expect(hasEvaV11Capability(context, "academy.content.publish")).toBe(true);
    expect(hasEvaV11Capability(context, "academy.company.read")).toBe(true);
    expect(context.capabilities).not.toContain("*");
  });

  it("does not infer Academy publishing authority for scoped commercial roles", () => {
    expect(hasEvaV11Capability(runtime(["supervisor"]), "academy.content.publish")).toBe(false);
    expect(hasEvaV11Capability(runtime(["franchise_manager"]), "academy.content.propose")).toBe(
      false,
    );
    expect(hasEvaV11Capability(runtime(["seller"]), "academy.company.read")).toBe(false);
  });
});
