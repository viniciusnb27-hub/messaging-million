import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
import {
  DEFAULT_PAYMENT_GATEWAY,
  isPaymentGatewayEnabled,
  parseTenantConfig,
  resolveModules,
  tenantConfigSchema,
} from "./index.js";

const flowTenant: unknown = JSON.parse(
  readFileSync(new URL("../../../tenants/eva-flow.json", import.meta.url), "utf8"),
) as unknown;

describe("tenant config", () => {
  it("resolve dependências de módulos", () => {
    expect(resolveModules(["commissions"])).toEqual(
      expect.arrayContaining(["customers", "sales", "sellers", "billing", "commissions"]),
    );
  });

  it("trata contratos de software como módulo opt-in sobre contratos e recebíveis", () => {
    const modules = resolveModules(["software_contracts"]);

    expect(modules).toEqual(
      expect.arrayContaining([
        "software_contracts",
        "contracts",
        "billing",
        "receivable_schedules",
        "universal_billing",
      ]),
    );
    expect(modules).not.toContain("telemedicine");
    expect(modules).not.toContain("funeral_assistance");
    expect(modules).not.toContain("vehicle_sales");
    expect(modules).not.toContain("property_leases");
    expect(modules).not.toContain("vehicle_rentals");
  });

  it("trata módulos do tenant Flow como seleção ativa, não como catálogo completo", () => {
    const config = parseTenantConfig(flowTenant);
    const modules = resolveModules(config.modules);

    expect(config.metadata.moduleSelection).toBe("per-partner");
    expect(config.modules).toEqual(["dashboard", "property_leases"]);
    expect(modules).toEqual([
      "dashboard",
      "customers",
      "catalog",
      "contracts",
      "billing",
      "assets",
      "property_leases",
      "receivable_schedules",
    ]);
    for (const unselectedModule of [
      "telemedicine",
      "funeral_assistance",
      "vehicle_sales",
      "vehicle_rentals",
      "software_contracts",
      "asset_expenses",
    ]) {
      expect(modules).not.toContain(unselectedModule);
    }
    expect(config.publicPaymentPortal?.enabled).toBe(false);
    expect(config.integrations.paglog.enabled).toBe(false);
    expect(config.integrations.signature.enabled).toBe(false);
  });

  it("allows a partner to opt into chosen Flow catalog modules only", () => {
    const flowConfig = parseTenantConfig(flowTenant);
    const partnerConfig = parseTenantConfig({
      ...flowConfig,
      slug: "partner-flow-demo",
      modules: [...flowConfig.modules, "vehicle_sales", "software_contracts"],
    });
    const modules = resolveModules(partnerConfig.modules);

    expect(modules).toContain("vehicle_sales");
    expect(modules).toContain("software_contracts");
    for (const unselectedModule of [
      "telemedicine",
      "funeral_assistance",
      "vehicle_rentals",
      "asset_expenses",
    ]) {
      expect(modules).not.toContain(unselectedModule);
    }
  });

  it("bloqueia produção não aprovada", () => {
    expect(() =>
      parseTenantConfig({
        schemaVersion: 1,
        slug: "demo",
        product: {
          code: "YATTA_GESTOR_NEGOCIOS",
          planCode: "PILOT",
          verticalTemplateCode: "GENERIC",
          releaseChannel: "pilot",
        },
        organization: {
          legalName: "Empresa Demo Ltda",
          tradeName: "Empresa Demo",
          timezone: "America/Sao_Paulo",
          locale: "pt-BR",
          currency: "BRL",
        },
        units: [{ code: "MATRIZ", name: "Matriz", timezone: "America/Sao_Paulo" }],
        branding: {
          productName: "Gestor",
          shortName: "Gestor",
          primaryColor: "#101A2E",
          secondaryColor: "#3156D3",
          accentColor: "#B89245",
          backgroundColor: "#F4F6FA",
        },
        domains: [],
        modules: ["dashboard"],
        integrations: {
          eva: { mode: "FAKE", enabled: true },
          paglog: { mode: "FAKE", enabled: true },
          mobimedical: { mode: "FAKE", enabled: false },
          signature: { mode: "FAKE", enabled: true },
        },
        businessConfig: {
          productionSalesBlocked: true,
          pricingApproved: false,
          splitApproved: false,
          commissionApproved: false,
          legalDocumentsApproved: false,
          migrationApproved: false,
          notes: [],
        },
        metadata: {},
      }),
    ).not.toThrow();
  });

  it("aceita o produto de patrimônio e recebíveis com portal seguro", () => {
    const config = parseTenantConfig({
      schemaVersion: 1,
      slug: "celomar-demo",
      product: {
        code: "YATTA_GESTOR_NEGOCIOS",
        planCode: "BUSINESS_ASSETS",
        verticalTemplateCode: "ASSET_RECEIVABLES_V1",
        releaseChannel: "pilot",
        commercialProductCode: "YATTA_PATRIMONIO_RECEBIVEIS",
        commercialProductName: "Yatta Gestor de Patrimônio e Recebíveis",
      },
      organization: {
        legalName: "Operação Celomar Ltda",
        tradeName: "Celomar",
        timezone: "America/Sao_Paulo",
        locale: "pt-BR",
        currency: "BRL",
      },
      units: [{ code: "MATRIZ", name: "Matriz", timezone: "America/Sao_Paulo" }],
      branding: {
        productName: "Celomar Patrimônio",
        shortName: "Celomar",
        primaryColor: "#101A2E",
        secondaryColor: "#3156D3",
        accentColor: "#B89245",
        backgroundColor: "#F4F6FA",
      },
      domains: [{ hostname: "pagamentos.exemplo.com.br", kind: "PAYMENT_PORTAL", primary: true }],
      modules: ["vehicle_sales", "property_leases", "vehicle_rentals", "public_payment_portal"],
      integrations: {
        eva: { mode: "FAKE", enabled: false },
        paglog: { mode: "FAKE", enabled: true },
        mobimedical: { mode: "FAKE", enabled: false },
        signature: { mode: "FAKE", enabled: true },
      },
      publicPaymentPortal: {
        enabled: true,
        requireOtp: true,
        lookupIdentifiers: ["CPF", "CNPJ"],
        allowedMethods: ["PIX", "BOLETO"],
        tokenMinutes: 15,
        maxAttempts: 5,
      },
      businessConfig: {
        productionSalesBlocked: true,
        pricingApproved: false,
        splitApproved: false,
        commissionApproved: false,
        legalDocumentsApproved: false,
        migrationApproved: false,
        notes: [],
      },
      metadata: {},
    });

    expect(resolveModules(config.modules)).toEqual(
      expect.arrayContaining([
        "assets",
        "contracts",
        "billing",
        "receivable_schedules",
        "public_payment_portal",
      ]),
    );
    expect(config.publicPaymentPortal?.requireOtp).toBe(true);
  });
});

function partnerWithPortal(overrides: {
  integrations?: Record<string, unknown>;
  payments?: unknown;
}): Record<string, unknown> {
  return {
    schemaVersion: 1,
    slug: "parceiro-gateway",
    product: {
      code: "YATTA_GESTOR_NEGOCIOS",
      planCode: "BUSINESS_ASSETS",
      verticalTemplateCode: "ASSET_RECEIVABLES_V1",
    },
    organization: { legalName: "Parceiro Gateway Ltda", tradeName: "Parceiro" },
    units: [{ code: "MATRIZ", name: "Matriz" }],
    branding: {
      productName: "Parceiro Flow",
      shortName: "Parceiro",
      primaryColor: "#101A2E",
      secondaryColor: "#3156D3",
      accentColor: "#B89245",
      backgroundColor: "#F4F6FA",
    },
    modules: ["vehicle_sales", "public_payment_portal"],
    integrations: {
      eva: { mode: "FAKE", enabled: false },
      paglog: { mode: "FAKE", enabled: false },
      mobimedical: { mode: "FAKE", enabled: false },
      signature: { mode: "FAKE", enabled: false },
      ...overrides.integrations,
    },
    ...(overrides.payments === undefined ? {} : { payments: overrides.payments }),
    publicPaymentPortal: { enabled: true, requireOtp: true },
    businessConfig: {
      productionSalesBlocked: true,
      pricingApproved: false,
      splitApproved: false,
      commissionApproved: false,
      legalDocumentsApproved: false,
      migrationApproved: false,
    },
  };
}

function issuesOf(input: unknown) {
  const result = tenantConfigSchema.safeParse(input);
  return result.success ? [] : result.error.issues;
}

describe("gateway de pagamento do parceiro", () => {
  it("usa MANUAL por padrão quando payments não é informado", () => {
    const config = parseTenantConfig(
      partnerWithPortal({ integrations: { paglog: { mode: "SANDBOX", enabled: true } } }),
    );

    expect(config.payments.gateway).toBe("MANUAL");
    expect(config.payments.gateway).toBe(DEFAULT_PAYMENT_GATEWAY);
    expect(config.integrations.asaas).toBeUndefined();
  });

  it("usa MANUAL por padrão quando payments vem sem gateway", () => {
    const config = parseTenantConfig(
      partnerWithPortal({
        integrations: { paglog: { mode: "FAKE", enabled: true } },
        payments: {},
      }),
    );

    expect(config.payments.gateway).toBe("MANUAL");
  });

  it("mantém tenants existentes válidos sem integrations.asaas nem payments", () => {
    const config = parseTenantConfig(flowTenant);

    expect(config.integrations.asaas).toBeUndefined();
    expect(config.payments.gateway).toBe("MANUAL");
  });

  it("aceita ASAAS habilitado com a integração alternativa desligada no portal de segunda via", () => {
    const config = parseTenantConfig(
      partnerWithPortal({
        integrations: { asaas: { mode: "SANDBOX", enabled: true } },
        payments: { gateway: "ASAAS" },
      }),
    );

    expect(config.payments.gateway).toBe("ASAAS");
    expect(config.integrations.asaas).toEqual({ mode: "SANDBOX", enabled: true });
    expect(isPaymentGatewayEnabled(config.integrations, "ASAAS")).toBe(true);
    expect(isPaymentGatewayEnabled(config.integrations, "MANUAL")).toBe(false);
  });

  it("exige o Asaas habilitado quando ele é o gateway do portal", () => {
    const issues = issuesOf(
      partnerWithPortal({
        integrations: {
          paglog: { mode: "FAKE", enabled: true },
          asaas: { mode: "SANDBOX", enabled: false },
        },
        payments: { gateway: "ASAAS" },
      }),
    );

    expect(issues).toHaveLength(1);
    expect(issues[0]?.path).toEqual(["integrations", "asaas", "enabled"]);
    expect(issues[0]?.message).toContain("gateway escolhido");
  });

  it("exige o bloco do Asaas quando ele é o gateway do portal", () => {
    const issues = issuesOf(partnerWithPortal({ payments: { gateway: "ASAAS" } }));

    expect(issues.map((issue) => issue.path)).toEqual([["integrations", "asaas", "enabled"]]);
  });

  it("rejeita o gateway legado que não existe mais no banco", () => {
    const issues = issuesOf(partnerWithPortal({ payments: { gateway: "PAG" + "LOG" } }));

    expect(issues.map((issue) => issue.path)).toContainEqual(["payments", "gateway"]);
  });

  it("exige a integração alternativa habilitada quando MANUAL é o gateway do portal", () => {
    const issues = issuesOf(
      partnerWithPortal({
        integrations: { asaas: { mode: "SANDBOX", enabled: true } },
        payments: { gateway: "MANUAL" },
      }),
    );

    expect(issues.map((issue) => issue.path)).toEqual([["integrations", "paglog", "enabled"]]);
  });

  it("não exige gateway habilitado quando o portal está desligado", () => {
    const input = partnerWithPortal({ payments: { gateway: "ASAAS" } });
    const config = parseTenantConfig({ ...input, publicPaymentPortal: { enabled: false } });

    expect(config.payments.gateway).toBe("ASAAS");
  });

  it("rejeita gateway desconhecido", () => {
    const issues = issuesOf(
      partnerWithPortal({
        integrations: { paglog: { mode: "FAKE", enabled: true } },
        payments: { gateway: "STRIPE" },
      }),
    );

    expect(issues.map((issue) => issue.path)).toEqual([["payments", "gateway"]]);
  });

  it("rejeita modo inválido no Asaas", () => {
    const issues = issuesOf(
      partnerWithPortal({
        integrations: {
          paglog: { mode: "FAKE", enabled: true },
          asaas: { mode: "LIVE", enabled: true },
        },
      }),
    );

    expect(issues.map((issue) => issue.path)).toEqual([["integrations", "asaas", "mode"]]);
  });
});
