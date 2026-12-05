import * as mobmedical from "./mobmedical.ts";
import { approvedClinicReturnUrl } from "./clinic-readiness.ts";

export type WhatsAppVideoProvider = Pick<
  typeof mobmedical,
  "getMedicalConfig" | "createEmergencyConsultation" | "assertApprovedProviderSessionUrl"
>;

const CPF_SHAPED_RE = /(?<!\d)(?:\d[\s.-]?){10}\d(?!\d)/g;

const CLINIC_WHATSAPP_VIDEO_PROVIDER_EFFECTS_ENV =
  "EVA_CLINIC_WHATSAPP_VIDEO_PROVIDER_EFFECTS_ENABLED";

/** Provider POSTs require explicit runtime effect authorization. */
export function clinicWhatsAppVideoProviderEffectsEnabled(
  value: string | null | undefined = Deno.env.get(CLINIC_WHATSAPP_VIDEO_PROVIDER_EFFECTS_ENV),
) {
  return value === "true";
}

function isPhoneNumberContext(message: string, candidateIndex: number) {
  const prefix = message.slice(Math.max(0, candidateIndex - 40), candidateIndex);
  return (
    /(?:\+?\s*55[\s().-]*)$/i.test(prefix) ||
    /(?:telefone|celular|whatsapp|whats|phone|fone|ligue|contato)\D{0,24}$/i.test(prefix)
  );
}

function cpfCandidates(message: string) {
  return [...message.matchAll(CPF_SHAPED_RE)].filter(
    (match) => typeof match.index === "number" && !isPhoneNumberContext(message, match.index),
  );
}

/** Extract at most one CPF-shaped value from the current inbound message. */
export function extractCpfConfirmationFromInboundMessage(message: string | null | undefined) {
  if (!message || message.length > 512) return null;
  const matches = cpfCandidates(message).map((match) => match[0]);
  const candidates = matches
    .map((value) => value.replace(/\D/g, ""))
    .filter((value) => value.length === 11);
  return candidates.length === 1 ? candidates[0] : null;
}

export function containsCpfShapedValue(message: string | null | undefined) {
  return Boolean(message && cpfCandidates(message).length > 0);
}

export function redactCpfCandidatesForModel(message: string) {
  return message.replace(CPF_SHAPED_RE, (candidate, offset: number) =>
    isPhoneNumberContext(message, offset) ? candidate : "[CPF OMITIDO PARA CONFERÊNCIA SEGURA]",
  );
}

/** Remove CPF-shaped values from every role before conversation data reaches a model. */
export function redactCpfCandidatesInHistory<T extends { content: unknown }>(history: T[]): T[] {
  return history.map((message) =>
    typeof message.content === "string"
      ? { ...message, content: redactCpfCandidatesForModel(message.content) }
      : message,
  );
}

/**
 * Executes the narrowly-scoped WhatsApp -> video command.  The caller only
 * supplies the conversation and an idempotency key; the database resolves the
 * patient, tenant, product and provider configuration.  In particular, CPF
 * and a provider URL are never accepted from WhatsApp or a browser.
 */
export async function issueWhatsAppVideoSession(options: {
  service: any;
  conversationId: string;
  idempotencyKey: string;
  cpfConfirmation?: string | null;
  medicalToken?: string | null;
  /** Número de WhatsApp cadastrado dispensa o CPF (flag eva.whatsapp_cadastro_chat); se o banco negar, segue o caminho com CPF. */
  holderPhone?: boolean;
  provider?: WhatsAppVideoProvider;
}): Promise<
  | { status: "ACTIVE"; sessionUrl: string; reused: boolean; externalEffects: boolean }
  | {
      status: "NEED_CPF" | "PENDING" | "UNKNOWN" | "DENIED";
      /** NO_COVERAGE: a conta confere, mas não há plano/direito ativo para abrir a vídeo. */
      reason?: "NO_COVERAGE";
      externalEffects: false;
    }
> {
  const cpfConfirmation = options.cpfConfirmation?.replace(/\D/g, "") || null;
  const provider = options.provider ?? mobmedical;
  if (!clinicWhatsAppVideoProviderEffectsEnabled()) {
    return { status: "DENIED", externalEffects: false };
  }
  // Never claim a provider operation when the server-held provider credential
  // is unavailable. The initial request can still establish the CPF prompt.
  if (cpfConfirmation && !options.medicalToken) return { status: "DENIED", externalEffects: false };
  let claimed =
    options.holderPhone && !cpfConfirmation
      ? await options.service.rpc("eva_whatsapp_consulta_video_claim", {
          p_conversation_id: options.conversationId,
          p_idempotency_key: options.idempotencyKey,
        })
      : null;
  const first = claimed?.data as Record<string, unknown> | null | undefined;
  // Conta confere mas sem cobertura: o caminho com CPF também negaria; devolve o motivo.
  if (first?.outcome === "DENIED" && first.reason === "NO_COVERAGE")
    return { status: "DENIED", reason: "NO_COVERAGE", externalEffects: false };
  if (!claimed || claimed.error || first?.outcome === "DENIED") {
    claimed = await options.service.rpc("eva_clinic_whatsapp_video_session_claim", {
      p_conversation_id: options.conversationId,
      p_idempotency_key: options.idempotencyKey,
      p_confirmed_cpf: cpfConfirmation,
    });
  }
  const { data, error } = claimed;
  if (error || !data || typeof data !== "object")
    return { status: "DENIED", externalEffects: false };
  const claim = data as Record<string, unknown>;
  if (claim.outcome === "NEED_CPF") return { status: "NEED_CPF", externalEffects: false };
  if (claim.outcome === "ACTIVE" && typeof claim.sessionUrl === "string") {
    return {
      status: "ACTIVE",
      sessionUrl: provider.assertApprovedProviderSessionUrl(claim.sessionUrl),
      reused: true,
      externalEffects: false,
    };
  }
  if (claim.outcome === "PENDING") return { status: "PENDING", externalEffects: false };
  if (
    claim.outcome !== "CLAIMED" ||
    typeof claim.attemptId !== "string" ||
    typeof claim.patientCpf !== "string" ||
    typeof claim.providerBaseUrl !== "string" ||
    typeof claim.providerAgentId !== "string"
  )
    return { status: "DENIED", externalEffects: false };

  const returnUrl = approvedClinicReturnUrl(
    Deno.env.get("EVA_CLINIC_EMERGENCY_RETURN_URL"),
    Deno.env.get("EVA_CLINIC_PATIENT_ORIGIN")?.trim(),
    true,
  );
  if (!returnUrl) {
    await options.service.rpc("eva_clinic_whatsapp_video_session_complete", {
      p_attempt_id: claim.attemptId,
      p_status: "UNKNOWN",
      p_consultation_code: null,
      p_magic_link: null,
      p_safe_error: "clinic_return_not_ready",
    });
    return { status: "UNKNOWN", externalEffects: false };
  }
  try {
    const config = provider.getMedicalConfig(claim.providerBaseUrl, options.medicalToken!);
    const created = await provider.createEmergencyConsultation(
      { cpf: claim.patientCpf, external_url: returnUrl },
      config,
    );
    const sessionUrl = provider.assertApprovedProviderSessionUrl(created.magic_link);
    if (new URL(sessionUrl).origin !== new URL(config.base).origin)
      throw new Error("provider_origin_mismatch");
    const { data: completed, error: completeError } = await options.service.rpc(
      "eva_clinic_whatsapp_video_session_complete",
      {
        p_attempt_id: claim.attemptId,
        p_status: "ACTIVE",
        p_consultation_code: created.consultation_code,
        p_magic_link: sessionUrl,
        p_safe_error: null,
      },
    );
    if (completeError || (completed as Record<string, unknown> | null)?.status !== "ACTIVE") {
      throw new Error("clinic_completion_mismatch");
    }
    return { status: "ACTIVE", sessionUrl, reused: false, externalEffects: true };
  } catch {
    await options.service.rpc("eva_clinic_whatsapp_video_session_complete", {
      p_attempt_id: claim.attemptId,
      p_status: "UNKNOWN",
      p_consultation_code: null,
      p_magic_link: null,
      p_safe_error: "provider_outcome_unknown",
    });
    return { status: "UNKNOWN", externalEffects: false };
  }
}
