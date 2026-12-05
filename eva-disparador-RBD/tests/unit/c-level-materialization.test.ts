import { describe, expect, it } from "vitest";
import { C_LEVEL_SPACES } from "@/lib/eva/c-level-spaces";
import { resolveEvaPostLoginPath } from "@/lib/eva/v11/workspace-routing";

describe("C-Level materialization", () => {
  it("exposes the seven executive spaces in reading order", () => {
    expect(C_LEVEL_SPACES.map((space) => [space.title, space.href])).toEqual([
      ["Visão geral", "/dashboard"],
      ["Financeiro", "/financeiro"],
      ["Comercial", "/crm"],
      ["MobiPedidos", "/mobipedidos"],
      ["Clínica", "/clinica"],
      ["Empresa", "/empresa"],
      ["Sistema EVA", "/sistema"],
    ]);
  });

  it("opens every space on one of its own destinations", () => {
    for (const space of C_LEVEL_SPACES) {
      expect(space.items.map((item) => item.href)).toContain(space.href);
    }
  });

  it("lands the server-confirmed C-Level owner in the material dashboard", () => {
    expect(
      resolveEvaPostLoginPath({
        role: "c_level",
        isCLevel: true,
        context: {
          userId: "owner",
          empresaId: "empresa",
          roles: ["c_level"],
          positionKeys: ["ceo"],
          capabilities: ["*"],
          businessUnitIds: [],
          primaryBusinessUnitId: null,
          featureFlags: {},
          ownerCLevel: true,
        },
      }),
    ).toBe("/dashboard");
  });
});
