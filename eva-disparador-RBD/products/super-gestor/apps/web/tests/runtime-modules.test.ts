import { describe, expect, it } from "vitest";
import { resolveRuntimeModules } from "../src/config/runtime-modules";

const selectedModules = ["dashboard", "property_leases"] as const;

describe("tenant runtime module access", () => {
  it("resolves only the tenant's selected modules after runtime validation", () => {
    expect(resolveRuntimeModules(selectedModules, { loading: false })).toEqual([
      "dashboard",
      "customers",
      "catalog",
      "contracts",
      "billing",
      "assets",
      "property_leases",
      "receivable_schedules",
    ]);
  });

  it("fails closed while the tenant runtime is loading or unavailable", () => {
    expect(resolveRuntimeModules(selectedModules, { loading: true })).toEqual([]);
    expect(
      resolveRuntimeModules(selectedModules, { loading: false, error: "runtime unavailable" }),
    ).toEqual([]);
  });
});
