import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { parseTenantConfig } from "@yatta/tenant-config";
import {
  bundledTenantProfiles,
  sanitizeTenantForBundle,
  selectTenantProfile,
} from "../src/config/tenant-bundle";

function readTenant(relative: string): unknown {
  return JSON.parse(readFileSync(new URL(relative, import.meta.url), "utf8")) as unknown;
}

describe("tenant embarcado no bundle", () => {
  it("o build de um perfil leva só o tenant desse perfil", () => {
    expect(bundledTenantProfiles("celomar")).toEqual(["celomar"]);
    expect(bundledTenantProfiles(" Flow ")).toEqual(["flow"]);
    expect(bundledTenantProfiles("cruzeiro")).toEqual(["cruzeiro"]);
    // Sem perfil, o hostname decide: cruzeiro e flow.
    expect(bundledTenantProfiles(undefined)).toEqual(["cruzeiro", "flow"]);
  });

  it("escolhe o perfil pelo build e, sem ele, pelo hostname", () => {
    expect(selectTenantProfile("celomar", "evaflow.yattatecnologia.com")).toBe("celomar");
    expect(selectTenantProfile(undefined, "evaflow.yattatecnologia.com")).toBe("flow");
    expect(selectTenantProfile("", "gestao.lutocruzeirodosul.com.br")).toBe("cruzeiro");
  });

  it("tira CNPJ, razão social, administrador e notas internas do tenant", () => {
    const raw = readTenant("../src/config/tenant.generated.json");
    const sanitized = sanitizeTenantForBundle(raw);
    const text = JSON.stringify(sanitized);
    expect(text).not.toContain("16.902.650/0001-62");
    expect(text).not.toContain("CRUZ DO SUL LTDA-ME");
    expect(text).not.toContain("admin@lutocruzeirodosul.com.br");
    expect(text).not.toContain("sourceContract");

    const tenant = parseTenantConfig(sanitized);
    expect(tenant.slug).toBe("luto-cruzeiro");
    expect(tenant.organization.taxId).toBeUndefined();
    expect(tenant.organization.legalName).toBe(tenant.organization.tradeName);
    expect(tenant.initialAdmin).toBeUndefined();
    expect(tenant.product.commercialProductCode).toBe("CRUZEIRO_LIFE");
    expect(tenant.modules).toContain("funeral_assistance");
  });

  it("mantém só os campos de metadata lidos pela tela", () => {
    const sanitized = sanitizeTenantForBundle({
      organization: { legalName: "Razão", tradeName: "Parceiro", taxId: "1" },
      metadata: { chargeTermsDefaults: { status: "SUGGESTION" }, pendingDefinitions: ["x"] },
      initialAdmin: { email: "a@b.com", fullName: "Admin" },
    }) as Record<string, unknown>;
    expect(sanitized.metadata).toEqual({ chargeTermsDefaults: { status: "SUGGESTION" } });
    expect(sanitized.initialAdmin).toBeUndefined();
    expect(sanitized.organization).toEqual({ tradeName: "Parceiro", legalName: "Parceiro" });
  });
});
