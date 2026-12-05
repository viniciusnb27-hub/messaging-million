import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { EVA_PORTFOLIO_PRODUCT_CODES } from "@/lib/eva/product-portfolio";
import {
  productBlocks,
  productCodeFromSlug,
  productSettingHref,
  productSlug,
} from "@/lib/eva/product-settings";

const read = (path: string) => readFileSync(resolve(process.cwd(), path), "utf8");
const page = () => read("src/pages/v11/ProductOperatingSystemV11Page.tsx");

describe("Produtos em cartões com ajustes centralizados", () => {
  it("lê o cadastro do produto e mostra o que falta como 'ainda não informado'", () => {
    expect(page()).toContain("fetchEvaProductByCode");
    expect(page()).toContain('const NOT_INFORMED = "Ainda não informado"');
    expect(page()).toContain('"Sem informação"');
  });

  it("tira da tela os textos e selos antigos", () => {
    const text = page();
    for (const removed of [
      "O que esta tela mostra",
      "Empresa selecionada",
      "Seu acesso",
      "Clientes e pacientes",
      "Gerenciar planos comerciais",
      "useAvailableEmpresas",
    ]) {
      expect(text).not.toContain(removed);
    }
    expect(text).not.toContain("<Flag");
  });

  it("fala português simples, sem jargão", () => {
    const text = page() + read("src/lib/eva/product-settings.ts");
    for (const jargon of [
      "Product Operating System",
      "Entity 360",
      "Readiness",
      "tenant",
      "Billing",
    ]) {
      expect(text).not.toContain(jargon);
    }
  });

  it("mostra um cartão clicável por produto, lido do portfólio único", () => {
    const text = page();
    expect(text).toContain("EVA_PORTFOLIO_PRODUCTS");
    expect(text).not.toContain("CARDAPIO_DIGITAL");
    expect(text).toContain("productSettingHref(product.code)");
    expect(EVA_PORTFOLIO_PRODUCT_CODES).toEqual([
      "MOBIMEDICAL",
      "MOBIPEDIDOS",
      "FREEMOBI",
      "CRUZEIRO_LIFE",
      "ACADEMY",
    ]);
  });

  it("organiza cada produto em Comercial, Financeiro e Produto", () => {
    for (const code of EVA_PORTFOLIO_PRODUCT_CODES) {
      expect(productBlocks(code).map((block) => block.key)).toEqual([
        "comercial",
        "financeiro",
        "produto",
      ]);
    }
  });

  it("MobiMedical concentra planos, degustação, cortesia e a referência LSX", () => {
    const keys = productBlocks("MOBIMEDICAL").flatMap((block) =>
      block.cards.map((card) => card.key),
    );
    for (const key of [
      "planos",
      "degustacao",
      "cortesia",
      "lsx",
      "imposto",
      "repasse",
      "clinica",
    ]) {
      expect(keys).toContain(key);
    }
    const lsx = productBlocks("MOBIMEDICAL")
      .flatMap((block) => block.cards)
      .find((card) => card.key === "lsx");
    expect(lsx?.edit).toBe("lsx");
  });

  it("a edição de cada ajuste existe em um único cartão", () => {
    const editors = EVA_PORTFOLIO_PRODUCT_CODES.flatMap((code) =>
      productBlocks(code).flatMap((block) => block.cards.filter((card) => card.edit)),
    );
    const names = editors.map((card) => card.edit);
    expect(new Set(names).size).toBe(names.length);
  });

  it("aceita a chave curta na URL e monta o endereço do ajuste", () => {
    expect(productCodeFromSlug("mobimedical")).toBe("MOBIMEDICAL");
    expect(productCodeFromSlug("cruzeiro-life")).toBe("CRUZEIRO_LIFE");
    expect(productCodeFromSlug("inexistente")).toBeUndefined();
    expect(productSlug("CRUZEIRO_LIFE")).toBe("cruzeiro-life");
    expect(productSettingHref("MOBIMEDICAL", "lsx")).toBe("/produtos/mobimedical?ajuste=lsx");
  });
});
