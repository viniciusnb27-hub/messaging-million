import { describe, expect, it } from "vitest";
import { resolveEvaPostLoginPath } from "@/lib/eva/v11/workspace-routing";
import type { EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";

function runtime(
  roles: string[],
  capabilities: string[],
  featureFlags: Record<string, boolean>,
): EvaV11RuntimeContext {
  return {
    userId: "user",
    empresaId: "empresa",
    roles,
    positionKeys: [],
    capabilities,
    businessUnitIds: [],
    primaryBusinessUnitId: null,
    featureFlags,
  };
}

describe("resolveEvaPostLoginPath", () => {
  it("routes seller to Meu Dia", () => {
    const context = runtime(["seller"], ["sales.workspace.read"], {
      "eva.seller_workspace": true,
    });

    expect(
      resolveEvaPostLoginPath({
        role: "seller",
        isCLevel: false,
        context,
      }),
    ).toBe("/crm/meu-dia");
  });

  it("keeps a dual-role account in Meu Dia when supervision is unavailable", () => {
    const context = runtime(["seller", "supervisor"], ["sales.workspace.read"], {
      "eva.seller_workspace": true,
    });

    expect(
      resolveEvaPostLoginPath({
        role: "supervisor",
        isCLevel: false,
        context,
      }),
    ).toBe("/crm/meu-dia");
  });

  it("routes the server-confirmed C-Level owner to the material dashboard", () => {
    const context = runtime(["c_level"], ["finance.management.read"], {
      "eva.finance_management": true,
    });
    context.ownerCLevel = true;

    expect(
      resolveEvaPostLoginPath({
        role: "c_level",
        isCLevel: true,
        context,
      }),
    ).toBe("/dashboard");
  });

  it("routes a C-Level operator to the executive shell", () => {
    const context = runtime(["c_level"], [], {});

    expect(
      resolveEvaPostLoginPath({
        role: "c_level",
        isCLevel: true,
        context,
      }),
    ).toBe("/dashboard");
  });

  it("keeps non-C-level fallback in CRM", () => {
    expect(
      resolveEvaPostLoginPath({
        role: "seller",
        isCLevel: false,
        context: null,
      }),
    ).toBe("/crm");
  });

  it("does not elevate a legacy C-Level role without server owner confirmation", () => {
    expect(
      resolveEvaPostLoginPath({
        role: "c_level",
        isCLevel: true,
        context: null,
      }),
    ).toBe("/crm");
  });

  it("does not elevate an operational admin to the executive workspace", () => {
    expect(
      resolveEvaPostLoginPath({
        role: "admin",
        isCLevel: false,
        context: runtime(["admin"], ["org.read"], {}),
      }),
    ).toBe("/crm");
  });
});
