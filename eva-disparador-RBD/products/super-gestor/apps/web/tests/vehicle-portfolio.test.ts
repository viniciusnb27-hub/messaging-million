import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { resolveModules, type PlatformModule } from "@yatta/tenant-config";
import { vehicleRentals, vehicleSales } from "../src/data/assets-mock-data";
import {
  buildVehicleMockAgreements,
  buildVehicleMockCustomers,
  buildVehicleMockReceivables,
} from "../src/data/vehicle-portfolio-mock-data";
import {
  buildCounterpartyPayload,
  emptyCounterpartyDraft,
  isValidCnpj,
  isValidCpf,
  validateCounterpartyDraft,
} from "../src/lib/counterparty-form";
import { resolvePortfolioProfile } from "../src/lib/portfolio-profile";
import {
  actionableReceivables,
  filterPortfolioAgreements,
  filterPortfolioCustomers,
  matchesMaskedDigits,
  summarizeReceivables,
} from "../src/lib/portfolio-summary";

const TODAY = "2026-10-17";

function tenantModules(file: string): PlatformModule[] {
  const config = JSON.parse(
    readFileSync(new URL(`../../../tenants/${file}`, import.meta.url), "utf8"),
  ) as { modules: PlatformModule[] };
  return resolveModules(config.modules);
}

function profileOf(modules: readonly PlatformModule[]) {
  const set = new Set(modules);
  return resolvePortfolioProfile((module) => set.has(module));
}

describe("perfil das telas de Clientes, Contratos e Financeiro", () => {
  it("usa veículos no Celomar, benefícios no Luto e a carteira genérica nos demais", () => {
    expect(profileOf(tenantModules("celomar-patrimonio.json"))).toBe("VEHICLES");
    expect(profileOf(tenantModules("luto-cruzeiro.json"))).toBe("FUNERAL");
    expect(profileOf(tenantModules("eva-flow.json"))).toBe("GENERIC");
  });

  it("só mostra conteúdo funerário com funeral_assistance ou telemedicine explícitos", () => {
    expect(profileOf(["customers", "telemedicine"])).toBe("FUNERAL");
    expect(profileOf(["vehicle_sales", "funeral_assistance"])).toBe("FUNERAL");
    expect(profileOf(["vehicle_rentals"])).toBe("VEHICLES");
    expect(profileOf(["assets", "property_leases"])).toBe("GENERIC");
  });

  it("mantém o conteúdo da Cruzeiro do Sul no produto CRUZEIRO_LIFE mesmo sem os módulos", () => {
    expect(resolvePortfolioProfile(() => false, "CRUZEIRO_LIFE")).toBe("FUNERAL");
    expect(resolvePortfolioProfile(() => false, "YATTA_PATRIMONIO_RECEBIVEIS")).toBe("GENERIC");
  });
});

describe("cadastro de cliente PF/PJ", () => {
  const person = {
    ...emptyCounterpartyDraft,
    displayName: "Motorista Teste",
    identifier: "529.982.247-25",
    billingPhone: "(41) 99999-0000",
    billingEmail: "Motorista@Example.test",
    postalCode: "80010-000",
    street: "Rua XV de Novembro",
    number: "100",
    complement: "Sala 2",
    district: "Centro",
    city: "Curitiba",
    state: "pr",
    driverLicenseNumber: "0123 4567 890",
  };

  it("valida CPF e CNPJ (inclusive alfanumérico)", () => {
    expect(isValidCpf("529.982.247-25")).toBe(true);
    expect(isValidCpf("111.111.111-11")).toBe(false);
    expect(isValidCnpj("11.222.333/0001-81")).toBe(true);
    expect(isValidCnpj("12.ABC.345/01DE-35")).toBe(true);
    expect(isValidCnpj("11.222.333/0001-80")).toBe(false);
  });

  it("envia endereço e CNH com os nomes combinados no payload de upsert-counterparty", () => {
    expect(validateCounterpartyDraft(person)).toEqual({});
    expect(buildCounterpartyPayload(person)).toEqual({
      externalReference: "",
      displayName: "Motorista Teste",
      legalName: "",
      tradeName: "",
      identifier: "52998224725",
      billingPhone: "41999990000",
      billingEmail: "motorista@example.test",
      status: "ACTIVE",
      postalCode: "80010000",
      street: "Rua XV de Novembro",
      number: "100",
      complement: "Sala 2",
      district: "Centro",
      city: "Curitiba",
      state: "PR",
      driverLicenseNumber: "01234567890",
    });
  });

  it("usa a razão social para empresa e não envia CNH", () => {
    const company = {
      ...person,
      personType: "LEGAL_ENTITY" as const,
      displayName: "Empresa Exemplo Ltda.",
      identifier: "11.222.333/0001-81",
      tradeName: "Exemplo",
    };
    expect(validateCounterpartyDraft(company)).toEqual({});
    expect(buildCounterpartyPayload(company)).toMatchObject({
      identifier: "11222333000181",
      legalName: "Empresa Exemplo Ltda.",
      tradeName: "Exemplo",
      driverLicenseNumber: "",
    });
  });

  it("aponta documento inválido, falta de contato, endereço incompleto e CNH curta", () => {
    expect(
      validateCounterpartyDraft({
        ...emptyCounterpartyDraft,
        displayName: "Jo",
        identifier: "123",
        city: "Curitiba",
        postalCode: "800",
        driverLicenseNumber: "123",
      }),
    ).toEqual({
      displayName: "Informe o nome completo.",
      identifier: "Informe um CPF válido.",
      billingPhone: "Informe o WhatsApp ou o e-mail de cobrança.",
      postalCode: "O CEP tem 8 dígitos.",
      street: "Informe o logradouro.",
      state: "Escolha a UF.",
      driverLicenseNumber: "A CNH tem 11 dígitos.",
    });
  });
});

describe("carteira demonstrativa de veículos", () => {
  const customers = buildVehicleMockCustomers(TODAY);
  const agreements = buildVehicleMockAgreements();
  const receivables = buildVehicleMockReceivables(TODAY);

  it("reusa os contratos das telas de venda e locação (mesmos ids para gerar a minuta)", () => {
    expect(agreements.map((row) => row.id)).toEqual([
      ...vehicleSales.map((row) => row.id),
      ...vehicleRentals.map((row) => row.id),
    ]);
    expect(agreements.every((row) => row.kind !== "PROPERTY_LEASE")).toBe(true);
    expect(receivables.every((row) => row.agreementType !== "PROPERTY_LEASE")).toBe(true);
  });

  it("calcula saldo e atraso de cada cliente a partir das parcelas", () => {
    const byName = Object.fromEntries(customers.map((row) => [row.name, row]));
    expect(byName["Carlos Almeida"]).toMatchObject({
      daysLate: 10,
      status: "OVERDUE",
      activeAgreements: 1,
    });
    // 17 parcelas de R$ 2.000,00 + multa 2% (R$ 40,00) + mora 1% a.m. por 10 dias (R$ 6,67).
    expect(byName["Carlos Almeida"].openBalanceCents).toBe(3_404_667n);
    expect(byName["Empresa Exemplo Ltda."]).toMatchObject({
      documentType: "CNPJ",
      activeAgreements: 0,
      openBalanceCents: 0n,
      status: "CURRENT",
    });
    expect(byName["João Ferreira"]).toMatchObject({ daysLate: 0, status: "OPEN" });
    expect(byName["Pedro Santos"]).toMatchObject({ daysLate: 9, status: "OVERDUE" });
    const totalOpen = customers.reduce((sum, row) => sum + row.openBalanceCents, 0n);
    expect(summarizeReceivables(receivables, TODAY).openCents).toBe(totalOpen);
  });

  it("resume vencidos, a vencer em 7 dias e o que pede ação em 30 dias", () => {
    const summary = summarizeReceivables(receivables, TODAY);
    expect(summary.overdueCount).toBe(3);
    expect(summary.overdueCustomers).toBe(2);
    expect(summary.dueSoonCount).toBe(2);
    expect(summary.salesOpenCents + summary.rentalsOpenCents).toBe(summary.openCents);
    expect(actionableReceivables(receivables, TODAY).map((row) => row.sequence)).toEqual([
      "8/24",
      "Semana 19",
      "Semana 20",
      "Semana 12",
      "Semana 21",
      "9/24",
    ]);
  });

  it("busca clientes por nome, CPF/CNPJ mascarado e telefone", () => {
    const ids = (search: string, status = "TODOS", type = "TODOS") =>
      filterPortfolioCustomers(customers, search, status, type).map((row) => row.name);
    expect(ids("pedro")).toEqual(["Pedro Santos"]);
    expect(ids("9051")).toEqual(["João Ferreira"]);
    expect(ids("(41) 99999-0182")).toEqual(["Carlos Almeida"]);
    expect(ids("", "TODOS", "CNPJ")).toEqual(["Empresa Exemplo Ltda."]);
    expect(ids("", "OVERDUE")).toEqual(["Carlos Almeida", "Pedro Santos"]);
    expect(matchesMaskedDigits("123.456.789-82", "***.***.***-82")).toBe(true);
    expect(matchesMaskedDigits("82", "***.***.***-51")).toBe(false);
  });

  it("filtra vendas e locações por texto, tipo e status", () => {
    expect(
      filterPortfolioAgreements(agreements, "kwid", "TODOS", "TODOS").map((row) => row.number),
    ).toEqual(["LOC-V-000030"]);
    expect(
      filterPortfolioAgreements(agreements, "", "VEHICLE_SALE", "TODOS").map((row) => row.number),
    ).toEqual(["VDA-000151", "VDA-000150"]);
    expect(
      filterPortfolioAgreements(agreements, "", "TODOS", "OVERDUE").map((row) => row.number),
    ).toEqual(["LOC-V-000028"]);
  });
});

describe("telas da Cruzeiro do Sul sem módulos de veículos", () => {
  it("escondem clientes e recebíveis de veículos dos dados demonstrativos compartilhados", async () => {
    const { assetCustomers, assetReceivables } = await import("../src/data/assets-mock-data");
    const { withoutVehicleCounterparties, withoutVehicleReceivables } =
      await import("../src/lib/vehicle-content-guard");
    expect(withoutVehicleCounterparties(assetCustomers).map((row) => row.name)).toEqual([
      "Mariana Costa",
      "Comercial Sul Ltda.",
    ]);
    expect(withoutVehicleReceivables(assetReceivables).map((row) => row.agreement)).toEqual([
      "LOC-I-000041",
    ]);
  });
});
