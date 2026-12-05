// Gravação da carteira da Luto (frente H25 / L25). Regras em handler.ts.
//
// Autenticada (verify_jwt = true). A empresa vem do tenantSlug e precisa vender
// planos (módulo funeral_assistance ou telemedicine, ou produto CRUZEIRO_LIFE);
// o usuário precisa ser membro ativo dela. Os comandos SQL rodam com
// service_role e conferem a permissão do usuário do JWT (actorProfileId).
// Nada do corpo do pedido é registrado em log (tem CPF).
import { gestorServe } from "../_shared/gestor/serve.ts";
import { authenticatedClient, serviceClient } from "../_shared/gestor/supabase.ts";
import { createLutoImportHandler, InvalidInput, todayInSaoPaulo } from "./handler.ts";

const planModules = ["funeral_assistance", "telemedicine"];
const CRUZEIRO_LIFE_PRODUCT_CODE = "CRUZEIRO_LIFE";

gestorServe(
  createLutoImportHandler({
    env: Deno.env,
    today: () => todayInSaoPaulo(),
    async authenticate(request) {
      const header = request.headers.get("authorization") ?? "";
      const token = header.toLowerCase().startsWith("bearer ") ? header.slice(7).trim() : "";
      if (!token) throw new InvalidInput("Entre na sua conta para continuar.", 401);
      const { data, error } = await authenticatedClient(request).auth.getUser(token);
      if (error || !data.user) throw new InvalidInput("Sessão expirada. Entre de novo.", 401);
      return { userId: data.user.id };
    },
    async resolveOrganization(tenantSlug, userId) {
      const service = serviceClient();
      const { data: tenant, error } = await service
        .from("platform_tenants")
        .select("id, organization_id, config")
        .eq("slug", tenantSlug)
        .eq("status", "ACTIVE")
        .maybeSingle();
      if (error) throw new Error("tenant lookup failed");
      if (!tenant?.organization_id) throw new InvalidInput("Empresa não encontrada.", 404);
      const organizationId = String(tenant.organization_id).toLowerCase();

      const config = (tenant.config ?? {}) as { product?: { commercialProductCode?: unknown } };
      if (config.product?.commercialProductCode !== CRUZEIRO_LIFE_PRODUCT_CODE) {
        const { data: modules, error: moduleError } = await service
          .from("tenant_module_entitlements")
          .select("module_code")
          .eq("tenant_id", tenant.id)
          .eq("organization_id", organizationId)
          .eq("enabled", true)
          .in("module_code", planModules);
        if (moduleError) throw new Error("module lookup failed");
        if (!modules?.length) {
          throw new InvalidInput(
            "A carteira de planos não está habilitada para esta empresa.",
            403,
          );
        }
      }

      const { data: membership, error: membershipError } = await service
        .from("organization_memberships")
        .select("id")
        .eq("organization_id", organizationId)
        .eq("profile_id", userId)
        .eq("status", "ACTIVE")
        .maybeSingle();
      if (membershipError) throw new Error("membership lookup failed");
      if (!membership) throw new InvalidInput("Você não tem acesso a esta empresa.", 403);
      return organizationId;
    },
    async rpc(name, input) {
      const { data, error } = await serviceClient().rpc(name, { input });
      return { data, error };
    },
  }),
);
