import {
  createServiceClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";
import { lookupCofreCompany } from "../_shared/cofre-cnpj.ts";
import { normalizeCnpj } from "../_shared/public-data/normalize.ts";

const inputSchema = z.object({
  empresa_id: z.string().uuid(),
  cnpj: z.string().trim().min(14).max(32),
});

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    requirePost(request);
    const user = await requireUser(request);
    const input = await readValidatedJson(request, inputSchema);
    let cnpj: string;
    try {
      cnpj = normalizeCnpj(input.cnpj);
    } catch {
      throw new HttpError(400, "invalid_cnpj", "Informe um CNPJ válido com 14 posições.");
    }

    const db = createServiceClient();
    const { data: grants, error: grantError } = await db
      .from("crm_cofre_access_grants")
      .select("scope,empresa_id")
      .eq("user_id", user.id)
      .eq("active", true)
      .eq("can_lookup", true)
      .limit(20);
    if (grantError) throw grantError;
    const grant = (grants ?? []).find(
      (item: { scope: string; empresa_id: string | null }) =>
        item.scope === "global" ||
        (item.scope === "tenant" && item.empresa_id === input.empresa_id),
    );
    if (!grant)
      throw new HttpError(403, "cofre_access_denied", "Seu acesso ao Cofre não foi liberado.");

    if (grant.scope === "tenant") {
      const { data: membership, error: membershipError } = await db
        .from("crm_empresa_members")
        .select("user_id")
        .eq("empresa_id", input.empresa_id)
        .eq("user_id", user.id)
        .eq("active", true)
        .maybeSingle();
      if (membershipError) throw membershipError;
      if (!membership)
        throw new HttpError(403, "tenant_access_denied", "Você não possui acesso a esta empresa.");
    }

    const payload = await lookupCofreCompany(db, cnpj);
    if (!payload) throw new HttpError(404, "cofre_lookup_failed", "CNPJ não encontrado no Cofre.");

    const basic = (payload as Record<string, unknown>).basic ?? null;
    const displayName =
      basic && typeof basic === "object"
        ? String(
            (basic as Record<string, unknown>).nomeFantasia ??
              (basic as Record<string, unknown>).razaoSocial ??
              "",
          ).trim() || null
        : null;
    const { data: companyRef, error: refError } = await db
      .from("crm_company_refs")
      .upsert(
        {
          empresa_id: input.empresa_id,
          cnpj_digits: cnpj,
          source_key: "cofre",
          display_name: displayName,
          source_updated_at: new Date().toISOString(),
          last_seen_at: new Date().toISOString(),
        },
        { onConflict: "empresa_id,cnpj_digits" },
      )
      .select("id")
      .single();
    if (refError) throw refError;

    await db.from("crm_company_events").insert({
      empresa_id: input.empresa_id,
      company_ref_id: companyRef.id,
      cnpj_digits: cnpj,
      event_type: "cofre_lookup",
      actor_user_id: user.id,
      metadata: { source: "cofre", fields: ["basic", "address", "tax", "simples", "ifood"] },
    });

    return jsonResponse(request, 200, { data: payload, company_ref_id: companyRef.id });
  } catch (error) {
    return errorResponse(request, error);
  }
});
