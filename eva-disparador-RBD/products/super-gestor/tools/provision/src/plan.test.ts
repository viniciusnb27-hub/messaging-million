import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { parseTenantConfig } from "@yatta/tenant-config";
import { createProvisionPlan } from "./plan.js";

const flowTenantInput: unknown = JSON.parse(
  readFileSync(new URL("../../../tenants/eva-flow.json", import.meta.url), "utf8"),
) as unknown;

describe("provision plan", () => {
  it("mantém produção bloqueada no primeiro tenant", async () => {
    const config = parseTenantConfig({
      schemaVersion: 1,
      slug: "demo",
      product: {
        code: "YATTA_GESTOR_NEGOCIOS",
        planCode: "STARTER",
        verticalTemplateCode: "GENERIC",
        releaseChannel: "pilot",
      },
      organization: {
        legalName: "Demo Ltda",
        tradeName: "Demo",
        timezone: "America/Sao_Paulo",
        locale: "pt-BR",
        currency: "BRL",
      },
      units: [{ code: "MATRIZ", name: "Matriz", timezone: "America/Sao_Paulo" }],
      branding: {
        productName: "Demo",
        shortName: "Demo",
        primaryColor: "#101A2E",
        secondaryColor: "#3156D3",
        accentColor: "#B89245",
        backgroundColor: "#F4F6FA",
      },
      domains: [],
      modules: ["commissions"],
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
    });
    const plan = createProvisionPlan(config);
    expect(plan.productionReady).toBe(false);
    expect(plan.modules).toContain("customers");
  });

  it("planeja o tenant Celomar sem habilitar integrações desnecessárias", () => {
    const config = parseTenantConfig({
      schemaVersion: 1,
      slug: "celomar-demo",
      product: {
        code: "YATTA_GESTOR_NEGOCIOS",
        planCode: "BUSINESS_ASSETS",
        verticalTemplateCode: "ASSET_RECEIVABLES_V1",
        releaseChannel: "pilot",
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
      domains: [],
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
    const plan = createProvisionPlan(config);
    expect(plan.modules).toContain("assets");
    expect(plan.modules).toContain("public_payment_portal");
    expect(plan.blockers).toContain("paglogProvider");
    expect(plan.blockers).not.toContain("mobimedicalProvider");
  });

  it("provisions only each Flow tenant's selected modules, not the full offer catalog", () => {
    const flowConfig = parseTenantConfig(flowTenantInput);
    const flowPlan = createProvisionPlan(flowConfig);

    expect(flowPlan.modules).toEqual([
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
      expect(flowPlan.modules).not.toContain(unselectedModule);
    }

    const partnerConfig = parseTenantConfig({
      ...flowConfig,
      slug: "partner-flow-demo",
      modules: [...flowConfig.modules, "vehicle_sales", "software_contracts"],
    });
    const partnerPlan = createProvisionPlan(partnerConfig);
    expect(partnerPlan.modules).toContain("vehicle_sales");
    expect(partnerPlan.modules).toContain("software_contracts");
    expect(partnerPlan.modules).not.toContain("asset_expenses");
  });
});
