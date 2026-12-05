import { describe, expect, it } from "vitest";
import { PRODUCTS_WORKSPACE_NAVIGATION } from "@/components/eva/ProductsWorkspaceShell";
import { EXECUTIVE_PRODUCT_CODES } from "@/hooks/useExecutiveOverview";
import { getCLevelSpace } from "@/lib/eva/c-level-spaces";
import {
  EVA_PORTFOLIO_PRODUCTS,
  canonicalEvaProductCode,
  cruzeiroLifeFacts,
  getEvaPortfolioProduct,
} from "@/lib/eva/product-portfolio";

describe("Cruzeiro Life facts", () => {
  it("shows the GestorFlow tenant and keeps external effects off unless explicitly on", () => {
    expect(
      cruzeiroLifeFacts({
        gestor: { tenantSlug: "luto-cruzeiro" },
        externalEffects: { messages: false, billing: false, telemedicine: false },
      }),
    ).toEqual({
      company: "GestorFlow · luto-cruzeiro",
      messages: "Desligado",
      billing: "Desligado",
      telemedicine: "Desligado",
    });
    expect(cruzeiroLifeFacts(null)).toEqual({
      company: "Ainda não informado",
      messages: "Desligado",
      billing: "Desligado",
      telemedicine: "Desligado",
    });
    expect(cruzeiroLifeFacts({ externalEffects: { billing: "true" } }).billing).toBe("Desligado");
  });
});

describe("product portfolio: one product, one code", () => {
  it("lists the five products the owner sells, each once", () => {
    expect(EVA_PORTFOLIO_PRODUCTS.map((product) => product.code)).toEqual([
      "MOBIMEDICAL",
      "MOBIPEDIDOS",
      "FREEMOBI",
      "CRUZEIRO_LIFE",
      "ACADEMY",
    ]);
    const names = EVA_PORTFOLIO_PRODUCTS.map((product) => product.name);
    expect(new Set(names).size).toBe(names.length);
  });

  it("resolves old spellings to the canonical code", () => {
    expect(canonicalEvaProductCode("CARDAPIO_DIGITAL")).toBe("MOBIPEDIDOS");
    expect(canonicalEvaProductCode("cardapio_digital")).toBe("MOBIPEDIDOS");
    expect(canonicalEvaProductCode("PRECIFICAKM")).toBe("PRECIFICA_KM");
    expect(getEvaPortfolioProduct("CARDAPIO_DIGITAL")?.name).toBe("MobiPedidos");
    expect(getEvaPortfolioProduct("GESTORFLOW")).toBeUndefined();
    expect(getEvaPortfolioProduct("PRECIFICA_KM")).toBeUndefined();
  });

  it("feeds the C-Level menu, the product tabs and the executive overview from the same list", () => {
    const productHrefs = EVA_PORTFOLIO_PRODUCTS.map((product) => product.href);
    const menu = getCLevelSpace("company")?.items.map((item) => item.href) ?? [];
    const tabs = PRODUCTS_WORKSPACE_NAVIGATION.map((item) => item.href);

    // "Clientes e instâncias" (registro central) não é produto: fica logo depois do Portfólio.
    expect(tabs).toEqual(["/produtos", "/produtos/instancias", ...productHrefs]);
    for (const href of productHrefs) expect(menu).toContain(href);
    expect(menu).not.toContain("/produtos/cardapio");
    expect([...EXECUTIVE_PRODUCT_CODES]).toEqual(EVA_PORTFOLIO_PRODUCTS.map((p) => p.code));

    const labels = getCLevelSpace("company")?.items.map((item) => item.label) ?? [];
    expect(labels.filter((label) => /card[aá]pio/i.test(label))).toEqual([]);
  });
});
