import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

const root = process.cwd();
const source = (path: string) => readFileSync(join(root, path), "utf8");

describe("EVA role UX surface contract", () => {
  it("keeps Meu Dia action-first without removing the governed seller controls", () => {
    const page = source("src/pages/v11/SellerHomeV11Page.tsx");

    expect(page).toContain("Precisa de você agora");
    expect(page).toContain("Continuar atendimento");
    expect(page).toContain("SellerStageDialog");
    expect(page).toContain("SellerFollowupDialog");
    expect(page).toContain("Comissão");
  });

  it("projects supervision from existing control-tower authorities as proposal-only", () => {
    const page = source("src/pages/v11/OperatingHubPages.tsx");

    expect(page).toContain("Central de Supervisão");
    // O painel Control Tower (shadow) saiu por decisão do dono (26/10).
    expect(page).not.toContain("<CrmControlTowerPanel");
    expect(page).toContain("NextBestActionPanel");
    expect(page).toContain("somente propostas");
  });

  it("keeps Minha Unidade scoped and explains share state without new identity authority", () => {
    const page = source("src/pages/v11/FranchiseHomeV11Page.tsx");

    expect(page).toContain("Minha Unidade");
    expect(page).toContain("somente à unidade vinculada");
    expect(page).toContain("crédito e repasse pausados");
    expect(page).toContain("não amplia o escopo para outras franquias");
    expect(page).toContain('name: "eva_unit_360"');
  });
});
