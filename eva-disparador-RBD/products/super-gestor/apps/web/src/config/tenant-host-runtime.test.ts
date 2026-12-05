import { describe, expect, it, vi } from "vitest";
import { resolveTenantByHost, type TenantRuntimeRow } from "./tenant-host-runtime";
import generatedTenant from "./tenant.generated.json";
import { parseTenantConfig } from "@yatta/tenant-config";

const row: TenantRuntimeRow = {
  tenant_slug: "acme",
  vertical: "ASSET_RECEIVABLES_V1",
  brand: {
    name: "Acme Gestão",
    logo_url: null,
    primary_color: "#112233",
    secondary_color: "#445566",
  },
  modules: ["dashboard", "customers"],
  support: { email: "ajuda@acme.com.br", whatsapp: "+5511999999999" },
};
const fallbackTenant = () => parseTenantConfig(generatedTenant);

describe("resolveTenantByHost", () => {
  it("host conhecido: aplica marca, vertical e módulos da RPC", async () => {
    const rpc = vi.fn().mockResolvedValue(row);
    const result = await resolveTenantByHost(" App.Acme.com.br ", { rpc });
    expect(rpc).toHaveBeenCalledWith("app.acme.com.br");
    if (result.status !== "ok") throw new Error("esperava ok");
    expect(result.source).toBe("runtime");
    expect(result.tenant.slug).toBe("acme");
    expect(result.tenant.product.verticalTemplateCode).toBe("ASSET_RECEIVABLES_V1");
    expect(result.tenant.branding.primaryColor).toBe("#112233");
    expect(result.tenant.branding.supportEmail).toBe("ajuda@acme.com.br");
    expect(result.tenant.modules).toEqual(["dashboard", "customers"]);
    expect(result.tenant.integrations.eva.enabled).toBe(false);
  });

  it("host desconhecido ou tenant desligado (null): não encontrado", async () => {
    const result = await resolveTenantByHost("x.com", { rpc: async () => null });
    expect(result).toEqual({ status: "not_found" });
  });

  it("erro da RPC: devolve erro, sem fallback", async () => {
    const result = await resolveTenantByHost("x.com", {
      rpc: async () => {
        throw new Error("boom");
      },
    });
    expect(result).toEqual({ status: "error", message: "boom" });
  });

  it("fallback estático ligado: usa o perfil do bundle em null e em erro", async () => {
    const staticFallback = fallbackTenant;
    const viaNull = await resolveTenantByHost("x.com", { rpc: async () => null, staticFallback });
    const viaError = await resolveTenantByHost("x.com", {
      rpc: async () => {
        throw new Error("boom");
      },
      staticFallback,
    });
    for (const result of [viaNull, viaError]) {
      if (result.status !== "ok") throw new Error("esperava ok");
      expect(result.source).toBe("static");
      expect(result.tenant.slug).toBe("luto-cruzeiro");
    }
  });

  it("host conhecido ignora o fallback", async () => {
    const result = await resolveTenantByHost("x.com", {
      rpc: async () => row,
      staticFallback: fallbackTenant,
    });
    if (result.status !== "ok") throw new Error("esperava ok");
    expect(result.source).toBe("runtime");
  });
});
