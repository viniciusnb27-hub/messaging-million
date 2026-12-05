import { sha256Hex as sha256 } from "../_shared/hash.ts";
import * as mobmedical from "../_shared/mobmedical.ts";
import {
  CLINIC_PATIENT_ONBOARDING_ACTIONS,
  patientLookupReceipt,
  nativePatientProviderRequest,
} from "../_shared/clinic-patient-onboarding.ts";
import {
  createServiceClient,
  createUserClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";

const schema = z
  .object({
    action: z.enum([...CLINIC_PATIENT_ONBOARDING_ACTIONS]),
    empresa_id: z.string().uuid().optional(),
    product_id: z.string().uuid().optional(),
    contract_id: z.string().uuid().optional(),
    consent_version: z.string().min(1).max(120).optional(),
    consented_at: z.string().datetime().optional(),
    cpf_digits: z
      .string()
      .regex(/^\d{11}$/)
      .optional(),
    idempotency_key: z.string().min(1).max(255).optional(),
    onboarding_id: z.string().uuid().optional(),
    acknowledge_provider_effect: z.literal(true).optional(),
  })
  .strict();

function approvedProviderBase(value: unknown): string {
  if (typeof value !== "string")
    throw new HttpError(409, "clinic_provider_not_ready", "Provider clínico indisponível.");
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    throw new HttpError(409, "clinic_provider_not_ready", "Provider clínico indisponível.");
  }
  if (
    url.protocol !== "https:" ||
    url.username ||
    url.password ||
    url.pathname !== "/" ||
    url.search ||
    url.hash
  )
    throw new HttpError(409, "clinic_provider_not_ready", "Provider clínico indisponível.");
  return url.origin;
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const user = await requireUser(request);
    const input = await readValidatedJson(request, schema);
    const service = createServiceClient();
    if (input.action === "context") {
      const { data, error } = await createUserClient(request).rpc(
        "eva_clinic_native_patient_onboarding_context",
      );
      if (error)
        throw new HttpError(
          403,
          "native_patient_context_denied",
          "Não foi possível localizar seu acesso MobiMedical.",
        );
      return jsonResponse(request, 200, data as Record<string, unknown>);
    }
    if (input.action === "register") {
      if (
        !input.empresa_id ||
        !input.product_id ||
        !input.contract_id ||
        !input.consent_version ||
        !input.consented_at ||
        !input.cpf_digits ||
        !input.idempotency_key
      )
        throw new HttpError(
          422,
          "native_patient_input_required",
          "Confira os dados obrigatórios de cadastro.",
        );
      const { data, error } = await service.rpc("eva_clinic_native_patient_onboarding_register", {
        p_actor_user_id: user.id,
        p_empresa_id: input.empresa_id,
        p_product_id: input.product_id,
        p_contract_id: input.contract_id,
        p_consent_version: input.consent_version,
        p_consented_at: input.consented_at,
        p_cpf_digits: input.cpf_digits,
        p_idempotency_key: input.idempotency_key,
      });
      if (error)
        throw new HttpError(
          403,
          "native_patient_registration_denied",
          "Não foi possível concluir a conferência do cadastro.",
        );
      return jsonResponse(request, 200, data as Record<string, unknown>);
    }
    if (!input.onboarding_id || input.acknowledge_provider_effect !== true)
      throw new HttpError(
        422,
        "native_patient_provision_ack_required",
        "Confirme o pedido de ativação para continuar.",
      );
    // Do not claim an irreversible attempt while this runtime cannot possibly
    // execute it. A disabled gate is a normal preflight state, not UNKNOWN.
    if (
      Deno.env.get("EVA_CLINIC_REAL_EFFECTS")?.trim() !== "1" ||
      Deno.env.get("EVA_CLINIC_NATIVE_ENROLLMENT_ENABLED")?.trim() !== "true"
    )
      throw new HttpError(
        409,
        "clinic_real_effect_gate_off",
        "A ativação clínica está aguardando liberação operacional.",
      );
    const { data: context, error: contextError } = await service.rpc(
      "eva_clinic_native_patient_onboarding_reconcile_context",
      { p_onboarding_id: input.onboarding_id, p_actor_user_id: user.id },
    );
    if (contextError || !context || typeof context !== "object")
      throw new HttpError(403, "native_patient_provision_denied", "Ativação não autorizada.");
    const state = context as Record<string, unknown>;
    if (state.outcome === "NOT_READY")
      return jsonResponse(request, 200, {
        onboardingId: input.onboarding_id,
        status: "NOT_READY",
        externalEffects: false,
      });
    if (input.action === "provision" && state.status !== "READY_TO_PROVISION")
      return jsonResponse(request, 202, {
        onboardingId: input.onboarding_id,
        status: state.status === "CLAIMED" ? "IN_PROGRESS" : state.status,
        externalEffects: false,
      });
    if (input.action === "reconcile" && !["CLAIMED", "UNKNOWN"].includes(String(state.status)))
      throw new HttpError(
        409,
        "native_patient_reconciliation_not_required",
        "Atualize o cadastro antes de continuar.",
      );
    // All configuration/document/GET checks precede the irreversible claim.
    // A failed preflight can be retried without inventing an uncertain POST.
    const agentId = state.defaultAgentId;
    if (typeof agentId !== "string") throw new Error("provider_not_ready");
    const [{ data: config }, documentResult] = await Promise.all([
      service
        .from("eva_clinic_product_config")
        .select("base_url")
        .eq("empresa_id", state.empresaId)
        .eq("product_id", state.productId)
        .eq("provider_key", "MOBIMEDICAL")
        .eq("enabled", true)
        .eq("effect_mode", "ACTIVE")
        .maybeSingle(),
      service.rpc("eva_clinic_native_patient_onboarding_document", {
        p_onboarding_id: input.onboarding_id,
        p_actor_user_id: user.id,
      }),
    ]);
    const doc = documentResult.data as Record<string, unknown> | null;
    if (documentResult.error || !doc || typeof doc.cpf !== "string" || typeof doc.name !== "string")
      throw new Error("provider_document_unavailable");
    if (
      doc.providerPlanId !== undefined &&
      (!Number.isSafeInteger(doc.providerPlanId) || Number(doc.providerPlanId) <= 0)
    )
      throw new Error("provider_plan_binding_invalid");
    const receiptOptions =
      typeof doc.providerPlanId === "number" ? { providerPlanId: doc.providerPlanId } : {};
    let providerConfig = mobmedical.getMedicalConfigFromEnv(approvedProviderBase(config?.base_url));
    let receipt = patientLookupReceipt(
      await nativePatientProviderRequest(fetch, providerConfig, { action: "lookup", cpf: doc.cpf }),
      doc.cpf,
      receiptOptions,
    );
    let claimed = false;
    let externalEffectPossible = false;
    if (input.action === "provision") {
      const { data: claim, error: claimError } = await service.rpc(
        "eva_clinic_native_patient_onboarding_claim",
        {
          p_onboarding_id: input.onboarding_id,
          p_actor_user_id: user.id,
        },
      );
      if (claimError || !claim)
        throw new HttpError(403, "native_patient_claim_denied", "Ativação não autorizada.");
      if (claim.outcome !== "CLAIMED")
        return jsonResponse(request, 200, { ...claim, externalEffects: false });
      claimed = true;
    }
    try {
      if (claimed) {
        const fresh = await service.rpc("eva_clinic_native_patient_onboarding_reconcile_context", {
          p_onboarding_id: input.onboarding_id,
          p_actor_user_id: user.id,
        });
        if (
          fresh.error ||
          fresh.data?.outcome !== "GET_RECONCILE_ONLY" ||
          fresh.data.status !== "CLAIMED" ||
          typeof fresh.data.defaultAgentId !== "string"
        )
          throw new Error("provider_scope_changed");
        const [freshConfig, freshDocument] = await Promise.all([
          service
            .from("eva_clinic_product_config")
            .select("base_url")
            .eq("empresa_id", fresh.data.empresaId)
            .eq("product_id", fresh.data.productId)
            .eq("provider_key", "MOBIMEDICAL")
            .eq("default_agent_id", fresh.data.defaultAgentId)
            .eq("enabled", true)
            .eq("effect_mode", "ACTIVE")
            .maybeSingle(),
          service.rpc("eva_clinic_native_patient_onboarding_document", {
            p_onboarding_id: input.onboarding_id,
            p_actor_user_id: user.id,
          }),
        ]);
        if (
          freshConfig.error ||
          freshDocument.error ||
          freshDocument.data?.cpf !== doc.cpf ||
          freshDocument.data?.providerPlanId !== doc.providerPlanId ||
          freshDocument.data?.bindingCommandId !== doc.bindingCommandId
        )
          throw new Error("provider_scope_changed");
        providerConfig = mobmedical.getMedicalConfigFromEnv(
          approvedProviderBase(freshConfig.data?.base_url),
        );
        // Repeat the exact lookup under the durable claim and refreshed runtime.
        receipt = patientLookupReceipt(
          await nativePatientProviderRequest(fetch, providerConfig, {
            action: "lookup",
            cpf: doc.cpf,
          }),
          doc.cpf,
          receiptOptions,
        );
      }
      if (receipt.outcome === "ABSENT" && input.action === "provision" && claimed) {
        externalEffectPossible = true;
        await nativePatientProviderRequest(fetch, providerConfig, {
          action: "create",
          patient: {
            name: doc.name,
            cpf: doc.cpf,
            email: typeof doc.email === "string" ? doc.email : undefined,
            phone: typeof doc.phone === "string" ? doc.phone : undefined,
            providerPlanId: typeof doc.providerPlanId === "number" ? doc.providerPlanId : undefined,
          },
        });
        receipt = patientLookupReceipt(
          await nativePatientProviderRequest(fetch, providerConfig, {
            action: "lookup",
            cpf: doc.cpf,
          }),
          doc.cpf,
          receiptOptions,
        );
      }
      if (receipt.outcome !== "VERIFIED") throw new Error("provider_receipt_not_found");
      const { data, error } = await service.rpc("eva_clinic_native_patient_onboarding_complete", {
        p_onboarding_id: input.onboarding_id,
        p_status: "VERIFIED",
        p_provider_receipt_ref: receipt.reference,
        p_receipt_sha256: await sha256(
          JSON.stringify({
            providerPatientId: receipt.reference,
            cpfSha256: await sha256(doc.cpf),
            status: "ACTIVE",
            isHolder: true,
            ...(typeof doc.providerPlanId === "number"
              ? { providerPlanId: doc.providerPlanId }
              : {}),
            verificationSource: "LSX_FILTER_PATIENTS",
          }),
        ),
        p_provider_client_ref_hash: await sha256(doc.cpf),
        p_safe_error: null,
      });
      if (error) throw new Error("provider_completion_failed");
      return jsonResponse(request, 200, {
        ...(data as Record<string, unknown>),
        externalEffects: externalEffectPossible,
      });
    } catch {
      if (input.action === "reconcile" && state.status === "CLAIMED")
        return jsonResponse(request, 202, {
          onboardingId: input.onboarding_id,
          status: "IN_PROGRESS",
          blindRetryAllowed: false,
          externalEffects: false,
        });
      await service.rpc("eva_clinic_native_patient_onboarding_complete", {
        p_onboarding_id: input.onboarding_id,
        p_status: "UNKNOWN",
        p_provider_receipt_ref: null,
        p_receipt_sha256: null,
        p_provider_client_ref_hash: null,
        p_safe_error: "provider_outcome_unknown",
      });
      return jsonResponse(request, 202, {
        onboardingId: input.onboarding_id,
        status: "UNKNOWN",
        blindRetryAllowed: false,
        externalEffects: externalEffectPossible,
      });
    }
  } catch (error) {
    return errorResponse(request, error);
  }
});
