import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { MemoryRouter } from "react-router-dom";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { filterAssetCustomers, filterFamilyCustomers } from "../src/pages/CustomersPage";

const customerPageState = vi.hoisted(() => ({
  families: [] as Array<{
    id: string;
    name: string;
    holder: string;
    phone: string;
    funeral: string;
    telemedicine: string;
    seller: string;
    balance: string;
  }>,
  counterparties: [] as Array<{
    id: string;
    name: string;
    documentType: string;
    document: string;
    contact: string;
    relationship: string;
    activeAgreements: number;
    openBalance: string;
    status: string;
  }>,
}));

vi.mock("../src/data/platform-data", () => ({
  useCustomers: () => ({
    data: customerPageState.families,
    isLoading: false,
    error: null,
    refetch: async () => undefined,
  }),
}));
vi.mock("../src/data/assets-platform-data", () => ({
  useAssetCustomers: () => ({
    data: customerPageState.counterparties,
    isLoading: false,
    error: null,
    refetch: async () => undefined,
  }),
}));
vi.mock("../src/config/TenantRuntime", () => ({
  useTenantRuntime: () => ({
    // Perfil do Luto Cruzeiro: planos funerários e telemedicina junto com ativos.
    hasModule: (module: string) =>
      ["assets", "funeral_assistance", "telemedicine"].includes(module),
    tenant: { product: { commercialProductCode: "YATTA_PATRIMONIO_RECEBIVEIS" } },
  }),
}));

import { CustomersPage } from "../src/pages/CustomersPage";

function renderCustomersPage() {
  return renderToStaticMarkup(createElement(MemoryRouter, null, createElement(CustomersPage)));
}

const rows = [
  {
    id: "1",
    name: "Família Oliveira",
    holder: "Carlos Oliveira",
    phone: "(41) 99999-0182",
    funeral: "ATIVO",
    telemedicine: "ATIVO",
    seller: "Vendedor A",
    balance: "Em dia",
  },
  {
    id: "2",
    name: "Família Santos",
    holder: "Márcia Santos",
    phone: "(41) 99999-7740",
    funeral: "SUSPENSO",
    telemedicine: "ATIVO",
    seller: "Vendedor B",
    balance: "Vencido",
  },
] as const;

describe("CustomersPage filters", () => {
  it("searches by holder phone or name and keeps only matching rows", () => {
    expect(filterFamilyCustomers(rows, "0182", "TODOS", "TODOS").map((row) => row.id)).toEqual([
      "1",
    ]);
  });

  it("filters by responsible seller and operational status", () => {
    expect(filterFamilyCustomers(rows, "", "Vendedor B", "OVERDUE").map((row) => row.id)).toEqual([
      "2",
    ]);
    expect(filterFamilyCustomers(rows, "", "Vendedor A", "SUSPENDED")).toEqual([]);
  });

  it("keeps funeral family records, including dependent counts, alongside asset counterparties", () => {
    const lutoFamily = {
      ...rows[0],
      id: "luto-1",
      name: "Família Luto Cruzeiro",
      funeral: "ATIVO",
      telemedicine: "NOT_CONTRACTED",
      dependentCount: 3,
    };
    const assets = [
      {
        name: "João Locatário",
        document: "***1234",
        contact: "(41) 99999-0000",
        relationship: "Locatário",
        status: "ACTIVE",
      },
    ];

    expect(filterFamilyCustomers([lutoFamily], "Cruzeiro", "TODOS", "TODOS")).toEqual([lutoFamily]);
    expect(filterFamilyCustomers([lutoFamily], "", "TODOS", "TODOS")[0]).toMatchObject({
      funeral: "ATIVO",
      dependentCount: 3,
    });
    expect(filterAssetCustomers(assets, "Locatário", "TODOS")).toEqual(assets);
  });
});

describe("CustomersPage domain coexistence", () => {
  beforeEach(() => {
    customerPageState.families = [
      {
        id: "family-1",
        name: "Família Cruzeiro",
        holder: "Titular Cruzeiro",
        phone: "(41) 99999-0101",
        funeral: "ATIVO",
        telemedicine: "SUSPENSO",
        seller: "Equipe Cruzeiro",
        balance: "Em dia",
      },
    ];
    customerPageState.counterparties = [
      {
        id: "asset-party-1",
        name: "Empresa locatária",
        documentType: "CNPJ",
        document: "**.***.***/****-**",
        contact: "contato de cobrança",
        relationship: "Locatário",
        activeAgreements: 1,
        openBalance: "R$ 1.000,00",
        status: "ACTIVE",
      },
    ];
  });

  it("renders funeral families and asset counterparties in separate sections", () => {
    const html = renderCustomersPage();

    expect(html).toContain("Família Cruzeiro");
    expect(html).toContain("Ativo");
    expect(html).toContain("Suspenso");
    expect(html).toContain("Clientes e empresas de ativos");
    expect(html).toContain("Empresa locatária");
    expect(html).toContain("Locatário");
  });

  it("shows real empty states independently for family and asset records", () => {
    customerPageState.families = [];
    customerPageState.counterparties = [];

    const html = renderCustomersPage();

    expect(html).toContain("Nenhuma família cadastrada");
    expect(html).toContain("Nenhum cliente de ativo cadastrado");
    expect(html).toContain('href="/operacoes/nova?tipo=counterparty"');
    expect(html).toContain("Nova contraparte");
  });
});
