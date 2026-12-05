import { describe, expect, it } from "vitest";
import generatedTenant from "./tenant.generated.json";
import { parseTenantConfig, resolveModules } from "@yatta/tenant-config";

describe("Cruzeiro Life demo module map", () => {
  it("exposes the AppShell workflow and operational subsections", () => {
    const tenant = parseTenantConfig(generatedTenant);
    const modules = resolveModules(tenant.modules);

    expect(modules).toEqual(
      expect.arrayContaining([
        "workflow_engine",
        "notifications",
        "document_builder",
        "universal_importer",
        "custom_fields",
        "public_payment_portal",
      ]),
    );
  });

  it("keeps the demo tenant on the Cruzeiro Life vertical", () => {
    const tenant = parseTenantConfig(generatedTenant);

    expect(tenant.slug).toBe("luto-cruzeiro");
    expect(tenant.product.commercialProductCode).toBe("CRUZEIRO_LIFE");
    expect(tenant.product.verticalTemplateCode).toBe("FUNERAL_TELEMEDICINE_V1");
    expect(tenant.modules).not.toContain("assets");
  });
});
