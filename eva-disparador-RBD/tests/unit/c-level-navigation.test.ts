import { describe, expect, it } from "vitest";
import {
  C_LEVEL_NAVIGATION_GROUPS,
  getMergedDestinations,
  searchCLevelFunctions,
} from "@/lib/eva/c-level-navigation";
import { C_LEVEL_SPACES } from "@/lib/eva/c-level-spaces";

describe("C-Level operating navigation", () => {
  const fullAccess = { capabilities: ["*"], ownerCLevel: true };

  it("projects the search groups from the executive spaces", () => {
    expect(C_LEVEL_NAVIGATION_GROUPS.map((group) => group.id)).toEqual(
      C_LEVEL_SPACES.map((space) => space.id),
    );
    expect(C_LEVEL_NAVIGATION_GROUPS.map((group) => group.actionHref)).toEqual(
      C_LEVEL_SPACES.map((space) => space.href),
    );
  });

  it("finds operational functions by intent without executing them", () => {
    expect(searchCLevelFunctions("aquecer chip", fullAccess)).toEqual(
      expect.arrayContaining([
        expect.objectContaining({
          label: "Chips",
          href: "/devices",
          availability: "available",
        }),
      ]),
    );
    expect(searchCLevelFunctions("aprovar pagamento", fullAccess)).toEqual(
      expect.arrayContaining([
        expect.objectContaining({
          label: "Aprovações financeiras",
          href: "/financeiro/operacao/aprovacoes",
        }),
      ]),
    );
    // Screens still in preparation stay off the menu and out of search until they are ready.
    expect(searchCLevelFunctions("mcp", fullAccess)).toEqual([]);
    expect(searchCLevelFunctions("orquestra", fullAccess)).toEqual([]);
  });

  // Decisão do dono de 26/10 (pedido 6): Academy sai da Empresa.
  it("leaves Academy out of the Empresa menu (it lives in Produtos → Academy)", () => {
    const company = C_LEVEL_NAVIGATION_GROUPS.find((group) => group.id === "company");
    expect(company?.items.map((item) => item.href)).not.toContain("/academy");
    expect(company?.items.map((item) => item.href)).not.toContain("/gestao/academy");
  });

  it("does not expose functions without the caller capability", () => {
    expect(searchCLevelFunctions("pipeline", { capabilities: ["executive.read"] })).toEqual([]);
    expect(searchCLevelFunctions("pipeline", { capabilities: ["sales.workspace.read"] })).toEqual(
      expect.arrayContaining([expect.objectContaining({ href: "/crm" })]),
    );
  });

  it("keeps owner-only screens out of search for executive operators", () => {
    const operatorHrefs = searchCLevelFunctions("integrações", { capabilities: ["*"] }).map(
      (result) => result.href,
    );
    const ownerHrefs = searchCLevelFunctions("integrações", fullAccess).map(
      (result) => result.href,
    );
    expect(operatorHrefs).not.toContain("/integracoes");
    expect(ownerHrefs).toContain("/integracoes");
  });

  it("never returns a placeholder destination", () => {
    const hrefs = searchCLevelFunctions("a", fullAccess).map((result) => result.href);
    expect(hrefs).not.toContain("/trabalho");
    expect(hrefs).not.toContain("/marketplace");
  });
});

describe("item 14: telas juntadas na tela-mãe (só no menu)", () => {
  const owner = {
    userId: "u",
    empresaId: "e",
    roles: ["c_level"],
    positionKeys: [],
    capabilities: ["*"],
    businessUnitIds: [],
    primaryBusinessUnitId: null,
    featureFlags: {},
    ownerCLevel: true,
    degraded: false,
  };
  const filhos = (mae: string) => getMergedDestinations(mae, owner).map((item) => item.href);

  it("cada grupo fica dentro da tela-mãe e fora das listas do hub", () => {
    expect(filhos("/dashboard")).toEqual(expect.arrayContaining(["/reports", "/operacao"]));
    expect(filhos("/financeiro")).toEqual(["/financeiro/fluxo-caixa"]);
    expect(filhos("/financeiro/operacao/receber")).toEqual(
      expect.arrayContaining([
        "/financeiro/operacao/pagar",
        "/financeiro/operacao/contratos",
        "/financeiro/operacao/aprovacoes",
      ]),
    );
    expect(filhos("/empresa")).toEqual(
      expect.arrayContaining([
        "/produtos/mobipedidos",
        "/produtos/freemobi",
        "/produtos/cruzeiro-life",
        "/produtos/academy",
      ]),
    );
    expect(filhos("/produtos")).not.toContain("/produtos/mobimedical");
    // Sistema: Saúde e Integrações são cartões do hub, não atalhos; Logs foi para o Comercial.
    expect(filhos("/sistema")).toEqual([]);
    // Aquecimento e Plano de chips viraram a tela Chips (/devices).
    expect(filhos("/devices")).toEqual([]);
    const contas = C_LEVEL_SPACES.flatMap((s) => s.items).find(
      (item) => item.href === "/financeiro/operacao/receber",
    );
    expect(contas?.label).toBe("Contas");
  });
});
