import { describe, expect, it } from "vitest";
import {
  resolveEvaPostLoginPath,
  resolveLegacyFinancePeopleRedirect,
} from "@/lib/eva/v11/workspace-routing";
import type { EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";

function runtime(
  roles: string[],
  capabilities: string[],
  featureFlags: Record<string, boolean> = {},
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
  it("projects an authorized seller into Meu Dia", () => {
    expect(
      resolveEvaPostLoginPath({
        role: "seller",
        isCLevel: false,
        context: runtime(["seller"], ["sales.workspace.read"], {
          "eva.seller_workspace": true,
        }),
      }),
    ).toBe("/crm/meu-dia");
  });

  it("does not project a seller without the seller role", () => {
    expect(
      resolveEvaPostLoginPath({
        role: "supervisor",
        isCLevel: false,
        context: runtime(["supervisor"], ["sales.workspace.read"], {
          "eva.seller_workspace": true,
        }),
      }),
    ).toBe("/crm");
  });

  it("projects an authorized supervisor into Supervisão", () => {
    expect(
      resolveEvaPostLoginPath({
        role: "supervisor",
        isCLevel: false,
        context: runtime(["supervisor"], ["supervision.workspace.read"]),
      }),
    ).toBe("/supervisao");
  });

  it("honors the active seller context for an authorized dual-role operator", () => {
    expect(
      resolveEvaPostLoginPath({
        role: "supervisor",
        isCLevel: false,
        activeContext: "seller",
        context: runtime(
          ["seller", "supervisor"],
          ["sales.workspace.read", "supervision.workspace.read"],
          { "eva.seller_workspace": true },
        ),
      }),
    ).toBe("/crm/meu-dia");
  });

  it("honors the active supervisor context for an authorized dual-role operator", () => {
    expect(
      resolveEvaPostLoginPath({
        role: "supervisor",
        isCLevel: false,
        activeContext: "supervisor",
        context: runtime(
          ["seller", "supervisor"],
          ["sales.workspace.read", "supervision.workspace.read"],
          { "eva.seller_workspace": true },
        ),
      }),
    ).toBe("/supervisao");
  });

  it("keeps a dual-role operator in the authorized seller surface when supervision is absent", () => {
    expect(
      resolveEvaPostLoginPath({
        role: "supervisor",
        isCLevel: false,
        context: runtime(["seller", "supervisor"], ["sales.workspace.read"], {
          "eva.seller_workspace": true,
        }),
      }),
    ).toBe("/crm/meu-dia");
  });

  it("keeps an unavailable role on the controlled CRM fallback", () => {
    expect(
      resolveEvaPostLoginPath({
        role: "supervisor",
        isCLevel: false,
        context: runtime(["supervisor"], []),
      }),
    ).toBe("/crm");
  });

  it("recovers a seller session restored to the legacy finance people route", () => {
    expect(
      resolveLegacyFinancePeopleRedirect(
        runtime(["seller"], ["sales.workspace.read"], { "eva.seller_workspace": true }),
      ),
    ).toBe("/crm/meu-dia");
  });

  it("does not redirect a supervisor without supervisor workspace authority", () => {
    expect(resolveLegacyFinancePeopleRedirect(runtime(["supervisor"], []))).toBeNull();
  });
});
