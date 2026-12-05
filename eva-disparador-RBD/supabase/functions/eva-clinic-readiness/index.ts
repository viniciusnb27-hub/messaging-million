import {
  createServiceClient,
  createUserClient,
  errorResponse,
  handlePreflight,
  jsonResponse,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";
import {
  approvedClinicProviderBaseUrl,
  approvedClinicReturnUrl,
  evaluateClinicReadiness,
} from "../_shared/clinic-readiness.ts";
import * as mobmedical from "../_shared/mobmedical.ts";
import { MOBIMEDICAL_ASAAS_INBOX_SCOPE } from "../_shared/asaas-payment-inbox-worker.ts";
import { readClinicFinancialSyncConfig } from "../_shared/clinic-financial-sync-config.ts";

const schema = z.object({ empresa_id: z.string().uuid() }).strict();

function approvedReturnOrigin(): boolean {
  const raw = Deno.env.get("EVA_CLINIC_EMERGENCY_RETURN_URL")?.trim();
  const publicOrigin = Deno.env.get("EVA_CLINIC_PATIENT_ORIGIN")?.trim();
  return Boolean(approvedClinicReturnUrl(raw, publicOrigin, true));
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    await requireUser(request);
    const input = await readValidatedJson(request, schema);
    const userClient = createUserClient(request);
    const { data: snapshot, error } = await userClient.rpc("eva_clinic_admin_snapshot", {
      p_empresa_id: input.empresa_id,
      p_product_code: "MOBIMEDICAL",
    });
    if (error || !snapshot) return jsonResponse(request, 403, { ok: false, code: "forbidden" });
    const service = createServiceClient();
    const readiness = await evaluateClinicReadiness(snapshot, input.empresa_id, async (agentId) => {
      const { data: agent, error: agentError } = await service
        .from("agents")
        .select("id")
        .eq("id", agentId)
        .eq("empresa_id", input.empresa_id)
        .eq("status", "active")
        .maybeSingle();
      if (agentError || !agent?.id) return { agentScopeValid: false, credentialConfigured: false };
      let credentialConfigured = false;
      try {
        mobmedical.getMedicalConfigFromEnv(snapshot?.config?.base_url);
        credentialConfigured = true;
      } catch {
        credentialConfigured = false;
      }
      return {
        agentScopeValid: true,
        credentialConfigured,
      };
    });
    const { config, ...status } = readiness;
    return jsonResponse(request, 200, {
      ok: true,
      config: {
        present: Boolean(config),
        enabled: config?.enabled === true,
        effectMode: config?.effect_mode ?? null,
        scopeValid: readiness.configScopeValid,
      },
      ...status,
      realEffectsEnabled: Deno.env.get("EVA_CLINIC_REAL_EFFECTS")?.trim() === "1",
      // Same reader as the inbox worker: shows a bad LSX sync setting before it
      // silently keeps the sync off. Codes and mode only, never secret values.
      financialSync: readClinicFinancialSyncConfig(
        (name) => Deno.env.get(name),
        MOBIMEDICAL_ASAAS_INBOX_SCOPE,
      ),
      approvedReturnOrigin: approvedReturnOrigin(),
      providerBaseApproved: approvedClinicProviderBaseUrl(config?.base_url),
      externalEffects: false,
    });
  } catch (error) {
    return errorResponse(request, error);
  }
});
