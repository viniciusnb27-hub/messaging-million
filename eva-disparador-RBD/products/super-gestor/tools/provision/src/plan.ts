import { createHash } from "node:crypto";
import { resolveModules, type TenantConfig } from "@yatta/tenant-config";

export interface ProvisionPlan {
  productCode: "YATTA_GESTOR_NEGOCIOS";
  tenantSlug: string;
  configHash: string;
  releaseChannel: string;
  organization: TenantConfig["organization"];
  units: TenantConfig["units"];
  modules: string[];
  domains: TenantConfig["domains"];
  integrations: TenantConfig["integrations"];
  productionReady: boolean;
  blockers: string[];
}

export function createProvisionPlan(config: TenantConfig): ProvisionPlan {
  const blockers: string[] = [];
  if (config.businessConfig.productionSalesBlocked) blockers.push("productionSalesBlocked");
  if (!config.businessConfig.pricingApproved) blockers.push("pricingApproved");
  if (!config.businessConfig.splitApproved) blockers.push("splitApproved");
  if (!config.businessConfig.commissionApproved) blockers.push("commissionApproved");
  if (!config.businessConfig.legalDocumentsApproved) blockers.push("legalDocumentsApproved");
  if (!config.businessConfig.migrationApproved) blockers.push("migrationApproved");

  for (const [name, integration] of Object.entries(config.integrations)) {
    if (integration.enabled && integration.mode !== "PRODUCTION") {
      blockers.push(`${name}Provider`);
    }
  }

  return {
    productCode: "YATTA_GESTOR_NEGOCIOS",
    tenantSlug: config.slug,
    configHash: createHash("sha256").update(JSON.stringify(config)).digest("hex"),
    releaseChannel: config.product.releaseChannel,
    organization: config.organization,
    units: config.units,
    modules: resolveModules(config.modules),
    domains: config.domains,
    integrations: config.integrations,
    productionReady: blockers.length === 0,
    blockers,
  };
}
