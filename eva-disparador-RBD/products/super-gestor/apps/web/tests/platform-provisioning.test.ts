import { describe, expect, it, vi } from "vitest";

const rpc = vi.fn();
vi.mock("../src/lib/supabase", () => ({ supabase: { from: vi.fn(), rpc } }));
vi.mock("../src/lib/env", () => ({ env: { useMocks: false } }));

const {
  buildProvisionPayload,
  normalizeHostname,
  provisionTenant,
  setTenantEnabled,
  slugify,
  validateProvisionForm,
} = await import("../src/lib/platform-provisioning");

const form = {
  vertical: "patrimonio" as const,
  slug: "acme-veiculos",
  displayName: " Acme Veículos ",
  legalName: "ACME VEICULOS LTDA",
  taxId: "12.345.678/0001-90",
  brandName: "",
  logoUrl: "",
  primaryColor: "#101A2E",
  secondaryColor: "#3156D3",
  supportEmail: "Suporte@Acme.com.br",
  supportWhatsapp: "+55 (11) 99999-0000",
  modules: ["dashboard", "billing"],
  hostname: "https://Gestao.Acme.com.br/login",
  ownerEmail: "Dono@Acme.com.br",
  reason: "Contrato assinado",
};

describe("platform-provisioning", () => {
  it("gera slug e normaliza domínio", () => {
    expect(slugify("Acme Veículos & Cia")).toBe("acme-veiculos-cia");
    expect(normalizeHostname("https://Gestao.Acme.com.br:443/x")).toBe("gestao.acme.com.br");
  });

  it("valida na mesma regra do banco", () => {
    expect(validateProvisionForm(form)).toEqual({});
    const errors = validateProvisionForm({
      ...form,
      slug: "Acme!",
      taxId: "123",
      primaryColor: "azul",
      logoUrl: "http://x",
      reason: "",
    });
    expect(Object.keys(errors).sort()).toEqual([
      "logoUrl",
      "primaryColor",
      "reason",
      "slug",
      "taxId",
    ]);
  });

  it("monta o payload sem dado sobrando", () => {
    const payload = buildProvisionPayload(form);
    expect(payload).toMatchObject({
      vertical: "patrimonio",
      slug: "acme-veiculos",
      displayName: "Acme Veículos",
      legal: { legalName: "ACME VEICULOS LTDA", taxId: "12345678000190" },
      brand: { name: "Acme Veículos", primaryColor: "#101A2E", secondaryColor: "#3156D3" },
      support: { email: "suporte@acme.com.br", whatsapp: "+5511999990000" },
      modules: ["dashboard", "billing"],
      domains: [{ hostname: "gestao.acme.com.br", kind: "APP", primary: true }],
      owner: { email: "dono@acme.com.br", expiresInDays: 7 },
    });
    expect(buildProvisionPayload({ ...form, ownerEmail: "", hostname: "" })).toMatchObject({
      domains: [],
    });
    expect(buildProvisionPayload({ ...form, ownerEmail: "" })).not.toHaveProperty("owner");
  });

  it("chama as RPCs e traduz a recusa de papel", async () => {
    rpc.mockResolvedValueOnce({
      data: { tenantId: "t1", tenantSlug: "acme-veiculos" },
      error: null,
    });
    await expect(provisionTenant(form)).resolves.toEqual({
      tenantId: "t1",
      tenantSlug: "acme-veiculos",
    });
    expect(rpc).toHaveBeenLastCalledWith("platform_provision_tenant", {
      payload: buildProvisionPayload(form),
    });

    rpc.mockResolvedValueOnce({ data: null, error: { message: "platform_admin_required" } });
    await expect(setTenantEnabled("t1", true, "ok ok")).rejects.toThrow(
      "Só administrador da plataforma Yatta pode fazer isso.",
    );
    expect(rpc).toHaveBeenLastCalledWith("platform_set_tenant_enabled", {
      p_tenant_id: "t1",
      p_enabled: true,
      p_reason: "ok ok",
    });
  });
});
