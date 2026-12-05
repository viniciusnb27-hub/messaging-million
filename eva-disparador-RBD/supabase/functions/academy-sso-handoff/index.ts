import {
  HttpError,
  createServiceClient,
  errorResponse,
  handlePreflight,
  jsonResponse,
  logEvent,
  requirePost,
  requireUser,
} from "../_shared/request-security.ts";
import {
  ACADEMY_SSO_ACTION,
  evaRoleFor,
  buildAcademyClaims,
  isAcademySsoEnabled,
  signAcademyAssertion,
} from "./core.ts";

// O corpo da requisicao e ignorado (clientes antigos ainda enviam { empresaId }); a
// resposta mantem action, assertion e expiresAt.
// Login unico EVA -> Yatta Academy: a identidade e o usuario autenticado da EVA
// (auth.users.id), nunca um id vindo do corpo. Desligado ate o dono ligar
// ACADEMY_SSO_ENABLED=true e criar EVA_SSO_SIGNING_SECRET (o mesmo do Academy).
function unavailable(): HttpError {
  return new HttpError(503, "academy_sso_unavailable", "Academy indisponivel.");
}

function denied(
  code = "academy_access_denied",
  message = "Academy nao esta liberada para este usuario.",
): HttpError {
  return new HttpError(403, code, message);
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    requirePost(request);
    if (!isAcademySsoEnabled(Deno.env.get("ACADEMY_SSO_ENABLED"))) {
      throw new HttpError(503, "academy_sso_disabled", "Academy indisponivel.");
    }
    const secret = Deno.env.get("EVA_SSO_SIGNING_SECRET")?.trim();
    if (!secret) throw unavailable();

    const user = await requireUser(request);
    const service = createServiceClient();

    const [profileResult, memberResult, rolesResult] = await Promise.all([
      service.from("profiles").select("name,email,active").eq("id", user.id).maybeSingle(),
      service
        .from("crm_empresa_members")
        .select("role")
        .eq("user_id", user.id)
        .eq("active", true)
        .limit(1),
      service.from("user_roles").select("role").eq("user_id", user.id),
    ]);
    if (profileResult.error || memberResult.error || rolesResult.error) throw unavailable();
    const profile = profileResult.data;
    const userRoles = (rolesResult.data ?? []).map((row) => String(row.role));
    // Mesmo criterio da SQL academy.eva_ensure_profile: perfil ativo, vinculo ativo em
    // crm_empresa_members e nao ser so cliente. Respostas 403 claras, nunca 503.
    if (!profile?.active) throw denied("academy_user_inactive", "Seu usuario esta inativo na EVA.");
    if ((memberResult.data ?? []).length === 0) {
      throw denied("academy_no_active_membership", "Seu usuario nao tem vinculo ativo na EVA.");
    }
    if (userRoles.includes("client") && userRoles.every((role) => role === "client")) {
      throw denied("academy_client_not_allowed", "O Academy e so para colaboradores da EVA.");
    }

    const email = typeof profile.email === "string" && profile.email ? profile.email : user.email;
    if (!email) throw denied();
    const claims = buildAcademyClaims({
      userId: user.id,
      email,
      name: typeof profile.name === "string" ? profile.name : null,
      role: evaRoleFor(userRoles.filter((role) => role !== "client")),
      nowSeconds: Math.floor(Date.now() / 1000),
      jti: crypto.randomUUID(),
    });
    const assertion = await signAcademyAssertion(claims, secret).catch(() => {
      throw unavailable();
    });

    logEvent("academy_sso_handoff_issued", { eva_role: claims.role });
    return jsonResponse(request, 200, {
      action: ACADEMY_SSO_ACTION,
      assertion,
      expiresAt: new Date(claims.exp * 1000).toISOString(),
    });
  } catch (error) {
    logEvent("academy_sso_handoff_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});
