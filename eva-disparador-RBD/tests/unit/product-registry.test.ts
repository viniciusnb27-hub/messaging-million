import { describe, expect, it } from "vitest";
import {
  slugify,
  tenantOpensForClient,
  validateNewTenant,
  type RegistryProduct,
  type RegistryTenant,
} from "@/lib/eva/product-registry";

const product = (registryEnabled: boolean) => ({ registryEnabled }) as RegistryProduct;
const tenant = (patch: Partial<RegistryTenant>) =>
  ({ enabled: true, status: "active", ...patch }) as RegistryTenant;

describe("central product registry helpers", () => {
  it("opens for the client only with product and instance on, in pilot or active", () => {
    expect(tenantOpensForClient(tenant({}), product(true))).toBe(true);
    expect(tenantOpensForClient(tenant({ status: "pilot" }), product(true))).toBe(true);
    expect(tenantOpensForClient(tenant({}), product(false))).toBe(false);
    expect(tenantOpensForClient(tenant({ enabled: false }), product(true))).toBe(false);
    expect(tenantOpensForClient(tenant({ status: "suspended" }), product(true))).toBe(false);
    expect(tenantOpensForClient(tenant({}), undefined)).toBe(false);
  });

  it("builds the short address like the database expects", () => {
    expect(slugify("  Celomar Ótica & Cia ")).toBe("celomar-otica-cia");
  });

  it("checks the new instance form before calling the database", () => {
    const base = {
      productCode: "GESTORFLOW",
      clientEmpresaId: "e1",
      slug: "celomar",
      displayName: "Celomar",
    };
    expect(validateNewTenant(base, "Piloto")).toEqual([]);
    expect(validateNewTenant({ ...base, slug: "Celo Mar" }, "Piloto")).toContain(
      "Endereço curto inválido.",
    );
    expect(validateNewTenant({ ...base, externalKind: "gestor_organization" }, "Piloto")).toContain(
      "Tipo e código da instância no produto vão juntos.",
    );
    expect(validateNewTenant(base, "")).toContain("Informe o motivo.");
  });
});
