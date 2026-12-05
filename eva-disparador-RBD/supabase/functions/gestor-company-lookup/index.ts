import { gestorServe } from "../_shared/gestor/serve.ts";
import { hmacSha256 } from "../_shared/gestor/hmac.ts";
import { hasOnlyCnpjFormatting, normalizeCnpj, validCnpj } from "../_shared/gestor/cnpj.ts";
import { corsHeaders, errorResponse, jsonResponse, requestId } from "../_shared/gestor/http.ts";
import { authenticatedClient, serviceClient } from "../_shared/gestor/supabase.ts";

const endpointPath = "/functions/v1/eva-public-data";
const noStoreHeaders = {
  "cache-control": "no-store, max-age=0",
  pragma: "no-cache",
  "x-content-type-options": "nosniff",
  "referrer-policy": "no-referrer",
};

function privateError(error: unknown, id: string, status: number): Response {
  const response = errorResponse(error, id, status);
  const headers = new Headers(response.headers);
  for (const [key, value] of Object.entries(noStoreHeaders)) headers.set(key, value);
  return new Response(response.body, { status: response.status, headers });
}

async function requireTenantWriteAccess(
  client: ReturnType<typeof serviceClient>,
  organizationId: string,
  actorId: string,
  propertyMode: "NEW" | "EXISTING",
) {
  const { data: membership, error: membershipError } = await client
    .from("organization_memberships")
    .select("id")
    .eq("organization_id", organizationId)
    .eq("profile_id", actorId)
    .eq("status", "ACTIVE")
    .maybeSingle();
  if (membershipError) throw membershipError;
  if (!membership?.id) throw new Error("Acesso ao tenant não autorizado.");

  const { data: membershipRoles, error: rolesError } = await client
    .from("membership_roles")
    .select("role_id")
    .eq("membership_id", membership.id);
  if (rolesError) throw rolesError;
  const roleIds = (membershipRoles ?? []).map((row) => String(row.role_id));
  if (!roleIds.length) throw new Error("Permissão para consultar CNPJ não autorizada.");

  const { data: rolePermissions, error: permissionsError } = await client
    .from("role_permissions")
    .select("permission_id")
    .in("role_id", roleIds);
  if (permissionsError) throw permissionsError;
  const permissionIds = [
    ...new Set((rolePermissions ?? []).map((row) => String(row.permission_id))),
  ];
  if (!permissionIds.length) throw new Error("Permissão para consultar CNPJ não autorizada.");

  const { data: permissions, error: codesError } = await client
    .from("permissions")
    .select("code")
    .in("id", permissionIds);
  if (codesError) throw codesError;
  const codes = new Set((permissions ?? []).map((row) => String(row.code)));
  const requiredPermissions = ["leases.write", "customers.write"];
  if (propertyMode === "NEW") requiredPermissions.push("assets.write");
  const mayManageAll = codes.has("admin.full");
  if (!mayManageAll && !requiredPermissions.every((code) => codes.has(code))) {
    throw new Error("Permissão para consultar CNPJ não autorizada.");
  }
}

async function enforceRateLimit(
  client: ReturnType<typeof serviceClient>,
  organizationId: string,
  actorId: string,
) {
  const { data, error } = await client.rpc("consume_company_lookup_rate_limit", {
    target_organization_id: organizationId,
    target_actor_id: actorId,
    max_attempts: 12,
    window_seconds: 900,
  });
  if (error) throw error;
  if (data !== true) throw new Error("Muitas consultas. Aguarde alguns minutos.");
}

gestorServe(async (request) => {
  const id = requestId(request);
  if (request.method === "OPTIONS") {
    return new Response(null, {
      status: 204,
      headers: { ...corsHeaders, ...noStoreHeaders },
    });
  }
  if (request.method !== "POST") {
    return jsonResponse({ error: "Method not allowed." }, 405, noStoreHeaders);
  }

  try {
    const contentLength = Number(request.headers.get("content-length") ?? 0);
    if (contentLength > 4_096) throw new Error("Solicitação muito grande.");
    if (!request.headers.get("content-type")?.toLowerCase().includes("application/json")) {
      throw new Error("Formato JSON inválido.");
    }
    const rawBodyText = await request.text();
    if (new TextEncoder().encode(rawBodyText).byteLength > 4_096) {
      throw new Error("Solicitação muito grande.");
    }
    let body: Record<string, unknown>;
    try {
      body = JSON.parse(rawBodyText) as Record<string, unknown>;
    } catch {
      throw new Error("Formato JSON inválido.");
    }
    const tenantSlug = String(body.tenantSlug ?? "").trim();
    const cnpj = normalizeCnpj(body.cnpj);
    const propertyMode = String(body.propertyMode ?? "")
      .trim()
      .toUpperCase();
    if (!tenantSlug) throw new Error("tenantSlug é obrigatório.");
    if (propertyMode !== "NEW" && propertyMode !== "EXISTING") {
      throw new Error("Modo do imóvel inválido.");
    }
    if (!hasOnlyCnpjFormatting(body.cnpj) || !validCnpj(cnpj)) throw new Error("CNPJ inválido.");

    const userClient = authenticatedClient(request);
    const { data: authData, error: authError } = await userClient.auth.getUser();
    if (authError || !authData.user) throw new Error("Sessão inválida.");

    const service = serviceClient();
    const { data: tenant, error: tenantError } = await service
      .from("platform_tenants")
      .select("id,organization_id,status")
      .eq("slug", tenantSlug)
      .eq("status", "ACTIVE")
      .single();
    if (tenantError || !tenant?.organization_id) throw new Error("Tenant não encontrado.");

    const { data: entitlement, error: entitlementError } = await service
      .from("tenant_module_entitlements")
      .select("enabled")
      .eq("tenant_id", tenant.id)
      .eq("module_code", "property_leases")
      .maybeSingle();
    if (entitlementError) throw entitlementError;
    if (!entitlement?.enabled) throw new Error("Módulo Gestão de Imóveis não habilitado.");

    await requireTenantWriteAccess(
      service,
      String(tenant.organization_id),
      authData.user.id,
      propertyMode,
    );

    const lookupUrl = Deno.env.get("GESTOR_EVA_CNPJ_LOOKUP_URL")?.trim();
    const sharedSecret = Deno.env.get("GESTOR_YATTA_SG_CNPJ_LOOKUP_HMAC_SECRET");
    const evaApiKey = Deno.env.get("GESTOR_EVA_SUPABASE_ANON_KEY")?.trim();
    if (!lookupUrl || !sharedSecret || !evaApiKey) {
      throw new Error("Integração de consulta de CNPJ ainda não foi configurada.");
    }
    if (new TextEncoder().encode(sharedSecret).byteLength < 32) {
      throw new Error("Configuração segura da integração de CNPJ indisponível.");
    }
    const target = new URL(lookupUrl);
    const isLocal = target.hostname === "localhost" || target.hostname === "127.0.0.1";
    const isEvaSupabase = target.hostname === "cuzhggjtfamlhdvbzafj.supabase.co";
    if (
      (target.protocol !== "https:" && !isLocal) ||
      (!isEvaSupabase && !isLocal) ||
      target.username !== "" ||
      target.password !== "" ||
      (!isLocal && target.port !== "" && target.port !== "443") ||
      target.pathname !== endpointPath ||
      target.search !== "" ||
      target.hash !== ""
    ) {
      throw new Error("Configuração segura da integração de CNPJ indisponível.");
    }
    await enforceRateLimit(service, String(tenant.organization_id), authData.user.id);

    const timestamp = String(Math.floor(Date.now() / 1000));
    const nonce = crypto.randomUUID();
    const payload = {
      tenant_slug: tenantSlug,
      organization_id: String(tenant.organization_id),
      actor_id: authData.user.id,
      capability: "company.cnpj.lookup",
      input: { cnpj },
      trace_id: crypto.randomUUID(),
      freshness_requirement: "fresh",
    };
    const rawBody = JSON.stringify(payload);
    const canonical = `POST\n${endpointPath}\n${timestamp}\n${nonce}\n${rawBody}`;
    const signature = await hmacSha256(sharedSecret, new TextEncoder().encode(canonical));

    let upstream: Response;
    try {
      upstream = await fetch(target, {
        method: "POST",
        headers: {
          "content-type": "application/json",
          apikey: evaApiKey,
          authorization: `Bearer ${evaApiKey}`,
          "x-yatta-timestamp": timestamp,
          "x-yatta-nonce": nonce,
          "x-yatta-signature": signature,
        },
        body: rawBody,
        signal: AbortSignal.timeout(15_000),
      });
    } catch {
      return privateError(new Error("Consulta interna de CNPJ indisponível."), id, 502);
    }
    const upstreamData = (await upstream.json().catch(() => null)) as Record<
      string,
      unknown
    > | null;
    if (!upstream.ok) {
      const publicMessage =
        upstreamData?.error &&
        typeof upstreamData.error === "object" &&
        typeof (upstreamData.error as Record<string, unknown>).message === "string"
          ? String((upstreamData.error as Record<string, unknown>).message)
          : "Consulta interna de CNPJ indisponível.";
      const status =
        upstream.status === 400 ||
        upstream.status === 404 ||
        upstream.status === 409 ||
        upstream.status === 422 ||
        upstream.status === 429 ||
        upstream.status === 503
          ? upstream.status
          : 502;
      return privateError(new Error(publicMessage), id, status);
    }
    if (!upstreamData?.data || typeof upstreamData.data !== "object") {
      return privateError(new Error("Consulta interna de CNPJ indisponível."), id, 502);
    }

    return jsonResponse(
      { data: upstreamData.data, metadata: upstreamData.metadata ?? {}, requestId: id },
      200,
      noStoreHeaders,
    );
  } catch (error) {
    const message = error instanceof Error ? error.message : "Falha inesperada.";
    const status = message.includes("Sessão")
      ? 401
      : message.includes("permiss") ||
          message.includes("autorizado") ||
          message.includes("não habilitado")
        ? 403
        : message.includes("Muitas consultas")
          ? 429
          : message.includes("não encontrado")
            ? 404
            : message.includes("CNPJ") ||
                message.includes("obrigatório") ||
                message.includes("muito grande") ||
                message.includes("Formato JSON")
              ? 422
              : message.includes("ainda não foi configurada") ||
                  message.includes("Configuração segura")
                ? 503
                : 500;
    return privateError(error, id, status);
  }
});
