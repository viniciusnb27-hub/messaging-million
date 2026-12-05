import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";

const state = vi.hoisted(() => ({
  invoices: {
    data: [] as Array<{
      number: string;
      customer: string;
      products: string;
      dueDate: string;
      total: string;
      status: string;
      method: string;
    }>,
    isLoading: false,
    error: null as Error | null,
  },
  receivables: {
    data: [] as Array<{
      id: string;
      agreement: string;
      customer: string;
      asset: string;
      sequence: string;
      dueDate: string;
      original: string;
      updated: string;
      status: string;
    }>,
    isLoading: false,
    error: null as Error | null,
  },
}));

vi.mock("../src/data/platform-data", () => ({ useInvoices: () => state.invoices }));
vi.mock("../src/data/assets-platform-data", () => ({
  useAssetReceivables: () => state.receivables,
}));
vi.mock("../src/config/TenantRuntime", () => ({
  // Perfil do Luto Cruzeiro: planos funerários e telemedicina junto com ativos.
  useTenantRuntime: () => ({
    hasModule: (module: string) =>
      ["assets", "funeral_assistance", "telemedicine"].includes(module),
    tenant: { product: { commercialProductCode: "CRUZEIRO_LIFE" } },
  }),
}));

import { FinancePage } from "../src/pages/FinancePage";

describe("FinancePage with assets enabled", () => {
  beforeEach(() => {
    state.invoices = { data: [], isLoading: false, error: null };
    state.receivables = { data: [], isLoading: false, error: null };
  });

  it("keeps funeral invoices and asset receivables in separate sections without fictional KPIs", () => {
    state.invoices.data = [
      {
        number: "F-1",
        customer: "Família Cruzeiro",
        products: "Funeral",
        dueDate: "01/10/2026",
        total: "R$ 80,00",
        status: "OPEN",
        method: "Boleto",
      },
    ];
    state.receivables.data = [
      {
        id: "R-1",
        agreement: "L-1",
        customer: "Locatário",
        asset: "Imóvel 1",
        sequence: "1/12",
        dueDate: "01/10/2026",
        original: "R$ 1.000,00",
        updated: "R$ 1.000,00",
        status: "OPEN",
      },
    ];
    const html = renderToStaticMarkup(createElement(FinancePage));
    expect(html).toContain("Faturas e cobranças");
    expect(html).toContain("Família Cruzeiro");
    expect(html).toContain("Recebíveis de ativos");
    expect(html).toContain("Locatário");
    expect(html).not.toContain("Receita contratada");
    expect(html).not.toContain("R$ 1,24 mi");
  });

  it("shows explicit empty states for both real datasets", () => {
    const html = renderToStaticMarkup(createElement(FinancePage));
    expect(html).toContain("Nenhuma fatura cadastrada");
    expect(html).toContain("Nenhum recebível de ativo cadastrado");
  });

  it("shows loading and error states from the corresponding real queries", () => {
    state.invoices.isLoading = true;
    state.receivables.error = new Error("receivables unavailable");
    const html = renderToStaticMarkup(createElement(FinancePage));
    expect(html).toContain('aria-label="Carregando faturas"');
    expect(html).toContain("receivables unavailable");
  });
});
