import { gestorServe } from "../_shared/gestor/serve.ts";
import { serviceClient } from "../_shared/gestor/supabase.ts";
import { createTenantRuntimeHandler, type TenantRow } from "./public-config.ts";

// Função pública (verify_jwt = false): devolve só campos públicos do tenant e
// acha o tenant pelo domínio de quem chama. Regras em public-config.ts (L8).
let client: ReturnType<typeof serviceClient> | null = null;
const currentClient = () => (client ??= serviceClient());

const handler = createTenantRuntimeHandler({
  async findActiveTenantsByHostname(hostname) {
    const { data, error } = await currentClient()
      .from("platform_tenants")
      .select("slug, config")
      .eq("status", "ACTIVE")
      .contains("config", { domains: [{ hostname }] })
      .limit(5);
    if (error) throw error;
    return (data ?? []) as TenantRow[];
  },
  async findActiveTenantBySlug(slug) {
    const { data, error } = await currentClient()
      .from("platform_tenants")
      .select("slug, config")
      .eq("status", "ACTIVE")
      .eq("slug", slug)
      .limit(1)
      .maybeSingle();
    if (error) throw error;
    return (data as TenantRow | null) ?? null;
  },
});

gestorServe(handler);
