import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

interface VerticalCatalogEntry {
  code: string;
  requiredModules: string[];
  optionalModules: string[];
  modules: string[];
}

interface PlanCatalogEntry {
  code: string;
  optionalModules: string[];
  modules: string[];
}

const productCatalog = JSON.parse(
  readFileSync(new URL("../../../config/product-factory/catalog.json", import.meta.url), "utf8"),
) as { verticals: VerticalCatalogEntry[] };
const productPlans = JSON.parse(
  readFileSync(new URL("../../../product/plans.json", import.meta.url), "utf8"),
) as { plans: PlanCatalogEntry[] };

describe("Flow modular catalog", () => {
  it("keeps six Flow product choices available as catalog optionals", () => {
    const flow = productCatalog.verticals.find(
      (vertical) => vertical.code === "FLOW_CONTRACTS_RECEIVABLES_V1",
    );
    if (!flow) throw new Error("Flow vertical missing");

    expect(flow.requiredModules).toEqual(
      expect.arrayContaining(["contracts", "billing", "universal_billing", "receivable_schedules"]),
    );
    const optionalModules = [
      "telemedicine",
      "funeral_assistance",
      "vehicle_sales",
      "vehicle_rentals",
      "property_leases",
      "software_contracts",
    ];
    expect(flow.optionalModules).toEqual(optionalModules);
    const flowPlan = productPlans.plans.find((plan) => plan.code === "FLOW_MODULAR");
    if (!flowPlan) throw new Error("Flow plan missing");
    expect(flowPlan.optionalModules).toEqual(optionalModules);
  });

  it("keeps funeral primary and enables optional telemedicine and property management for Cruzeiro", () => {
    const cruzeiro = productCatalog.verticals.find(
      (vertical) => vertical.code === "FUNERAL_TELEMEDICINE_V1",
    );
    if (!cruzeiro) throw new Error("Cruzeiro vertical missing");
    const businessPlan = productPlans.plans.find((plan) => plan.code === "BUSINESS_VERTICAL");
    if (!businessPlan) throw new Error("Business plan missing");

    expect(cruzeiro.requiredModules).toContain("funeral_assistance");
    expect(cruzeiro.optionalModules).toContain("telemedicine");
    expect(cruzeiro.optionalModules).toContain("property_leases");
    expect(cruzeiro.modules).toEqual(
      expect.arrayContaining(["assets", "property_leases", "receivable_schedules"]),
    );
    expect(businessPlan.optionalModules).toContain("telemedicine");
    expect(businessPlan.optionalModules).toContain("property_leases");
    expect(businessPlan.modules).toEqual(
      expect.arrayContaining(["assets", "property_leases", "receivable_schedules"]),
    );
  });
});
