import { describe, expect, it } from "vitest";
import { buildFranchiseWorkspaceBranding } from "@/lib/eva/v11/franchise-workspace-branding";

describe("EVA single-platform franchise workspace branding", () => {
  it("derives a presentation from the already-authorized unit only", () => {
    expect(
      buildFranchiseWorkspaceBranding({
        unitId: "unit-abc-123",
        unitName: "Mobi Curitiba",
        unitCode: "MOBI-CTB",
      }),
    ).toEqual({
      workspaceLabel: "Espaço da franquia",
      eyebrow: "EVA • Franquia",
      title: "Mobi Curitiba",
      subtitle: "Unidade MOBI-CTB",
      description:
        "Visão operacional da sua unidade dentro da plataforma EVA. A apresentação não cria uma instância, credencial ou autoridade independente.",
    });
  });

  it("falls back to the immutable unit reference without creating a separate identity", () => {
    const presentation = buildFranchiseWorkspaceBranding({
      unitId: "unit-abcdef123",
      unitName: "  ",
      unitCode: "  ",
    });

    expect(presentation.title).toBe("Unidade EVA");
    expect(presentation.subtitle).toBe("Unidade unit-abc");
    expect(Object.keys(presentation)).not.toContain("empresaId");
    expect(Object.keys(presentation)).not.toContain("capabilities");
    expect(Object.keys(presentation)).not.toContain("credentials");
  });
});
