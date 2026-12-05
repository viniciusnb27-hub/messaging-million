import { describe, expect, it } from "vitest";
import { getDashboardMetricsDiagnostic } from "@/pages/Dashboard";

describe("getDashboardMetricsDiagnostic", () => {
  it("classifies database authorization failures without logging request data", () => {
    expect(
      getDashboardMetricsDiagnostic({ code: "42501", message: "sensitive database detail" }),
    ).toEqual({
      source: "get_operational_report",
      category: "authorization",
      code: "42501",
    });
  });

  it("keeps an unavailable RPC distinct from schema drift", () => {
    expect(getDashboardMetricsDiagnostic({ code: "PGRST202" }).category).toBe("rpc_contract");
    expect(getDashboardMetricsDiagnostic({ code: "42P01" }).category).toBe("schema_contract");
  });

  it("fails closed to an unknown redacted diagnostic", () => {
    expect(getDashboardMetricsDiagnostic({ message: "do not log me" })).toEqual({
      source: "get_operational_report",
      category: "unknown",
      code: "unknown",
    });
  });
});
