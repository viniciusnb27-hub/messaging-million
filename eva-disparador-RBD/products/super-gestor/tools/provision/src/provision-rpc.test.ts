import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { parseTenantConfig } from "@yatta/tenant-config";
import { isPlaceholderAdminEmail, isTestAdminEmail, PROVISION_RPC } from "./provision-rpc.js";

const read = (relative: string) => readFileSync(new URL(relative, import.meta.url), "utf8");

describe("provision rpc", () => {
  it("chama a porta pública criada na migration, não a função do schema app", () => {
    const cli = read("./cli.ts");
    const migration = read(
      "../../../supabase/migrations/202610190010_luto_provision_public_wrapper.sql",
    );
    expect(PROVISION_RPC).toBe("command_provision_tenant");
    expect(cli).toContain("client.rpc(PROVISION_RPC");
    expect(cli).not.toContain('rpc("provision_yatta_tenant"');
    expect(migration).toContain("create or replace function public.command_provision_tenant");
    expect(migration).toMatch(
      /revoke all on function public\.command_provision_tenant\(jsonb\) from public, anon, authenticated;/,
    );
    expect(migration).toMatch(
      /grant execute on function public\.command_provision_tenant\(jsonb\) to service_role;/,
    );
  });

  it("separa e-mail pendente, e-mail de teste e e-mail real", () => {
    expect(isPlaceholderAdminEmail("A_DEFINIR@cliente.com.br")).toBe(true);
    expect(isPlaceholderAdminEmail("admin@example.com")).toBe(true);
    expect(isTestAdminEmail("admin.teste@luto-teste.invalid")).toBe(true);
    expect(isTestAdminEmail("operador@celomar.example.test")).toBe(true);
    expect(isTestAdminEmail("admin@lutocruzeirodosul.com.br")).toBe(false);
    expect(isPlaceholderAdminEmail("admin@lutocruzeirodosul.com.br")).toBe(false);
  });
});

describe("tenant de testes da Luto", () => {
  const real = parseTenantConfig(JSON.parse(read("../../../tenants/luto-cruzeiro.json")));
  const test = parseTenantConfig(JSON.parse(read("../../../tenants/luto-cruzeiro.test.json")));

  it("é a mesma empresa, com administrador fictício e domínio de teste", () => {
    expect(test.slug).toBe(real.slug);
    expect(test.product).toEqual(real.product);
    expect(test.modules).toEqual(real.modules);
    expect(test.integrations).toEqual(real.integrations);
    expect(test.initialAdmin?.email).toBe("admin.teste@luto-teste.invalid");
    expect(isTestAdminEmail(test.initialAdmin?.email ?? "")).toBe(true);
    expect(test.domains.map((domain) => domain.hostname)).toEqual([
      "luto-teste.yattatecnologia.com",
    ]);
    expect(test.businessConfig.productionSalesBlocked).toBe(true);
  });

  it("não usa os domínios nem o e-mail reais da Luto", () => {
    const realHosts = real.domains.map((domain) => domain.hostname);
    expect(test.domains.some((domain) => realHosts.includes(domain.hostname))).toBe(false);
    expect(test.initialAdmin?.email).not.toBe(real.initialAdmin?.email);
    expect(JSON.stringify(test)).not.toContain("lutocruzeirodosul");
  });
});
