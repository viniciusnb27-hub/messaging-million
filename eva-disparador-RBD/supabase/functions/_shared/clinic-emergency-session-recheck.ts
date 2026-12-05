import { lookupConsultationHistory } from "./clinic-consultation-history.ts";

type Service = {
  rpc(name: string, input: Record<string, unknown>): PromiseLike<{ data: unknown; error: unknown }>;
};
type Target = {
  attemptId: string;
  consultationCode: string;
  createdAt: string;
  empresaId: string;
  productId: string;
  clientId: string;
  cpf: string;
  providerBaseUrl: string;
};
export type EmergencyRecheckResult = {
  outcome: "NONE" | "OPEN" | "FINISHED" | "CANCELED" | "UNVERIFIED";
  usageRestored: boolean;
  /** Motivo (sem dado pessoal) quando a conferência na LSX não rodou ou não provou nada. */
  reason?: string;
  /** Sessão conferida, para registrar a prova de OPEN. */
  attemptId?: string;
};

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const TIMESTAMP = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,9})?(?:Z|[+-]\d\d:\d\d)$/;
const unverified: EmergencyRecheckResult = { outcome: "UNVERIFIED", usageRestored: false };

export type EmergencyHistoryTarget = Target;

export function validTarget(
  value: unknown,
  scope: { empresaId: string; productId: string; beneficiaryClientId: string },
  base: string,
): value is Target {
  if (!value || typeof value !== "object" || Array.isArray(value)) return false;
  const t = value as Target;
  try {
    return (
      UUID.test(t.attemptId) &&
      t.empresaId === scope.empresaId &&
      t.productId === scope.productId &&
      t.clientId === scope.beneficiaryClientId &&
      typeof t.cpf === "string" &&
      /^\d{11}$/.test(t.cpf) &&
      typeof t.consultationCode === "string" &&
      /^[^\s\p{Cc}]{1,180}$/u.test(t.consultationCode) &&
      typeof t.createdAt === "string" &&
      TIMESTAMP.test(t.createdAt) &&
      new URL(t.providerBaseUrl).origin === new URL(base).origin
    );
  } catch {
    return false;
  }
}

/**
 * Before an ACTIVE video-visit link is reused, ask LSX's authenticated
 * consultation history (read-only) whether that visit is still open. Only
 * provider proof closes the session, through the same terminal receipt the
 * history worker writes; a CANCELED proof of a paid visit gives the use back.
 * Anything ambiguous leaves the session untouched. This never throws: the
 * claim that follows still applies its own rules (and the 6-hour expiry).
 */
export async function recheckEmergencySessionBeforeReuse(
  dependencies: {
    service: Service;
    config: { base: string; token: string };
    fetcher?: typeof fetch;
  },
  scope: {
    actorUserId: string;
    empresaId: string;
    productId: string;
    beneficiaryClientId: string;
  },
): Promise<EmergencyRecheckResult> {
  try {
    const { data, error } = await dependencies.service.rpc(
      "eva_clinic_emergency_session_recheck_target",
      {
        p_actor_user_id: scope.actorUserId,
        p_empresa_id: scope.empresaId,
        p_product_id: scope.productId,
        p_beneficiary_client_id: scope.beneficiaryClientId,
      },
    );
    if (error || !data || typeof data !== "object")
      return { ...unverified, reason: "recheck_target_rpc_failed" };
    const target = (data as { target?: unknown }).target;
    if (target === null) {
      const why = (data as { reason?: unknown }).reason;
      return {
        outcome: "NONE",
        usageRestored: false,
        reason: typeof why === "string" && /^[a-z_]{1,60}$/.test(why) ? why : "no_target",
      };
    }
    if (!validTarget(target, scope, dependencies.config.base))
      return { ...unverified, reason: "recheck_target_invalid" };
    return await confirmEmergencySessionWithHistory(dependencies, target);
  } catch {
    return unverified;
  }
}

/**
 * The provider-history proof for one already validated session: a read-only
 * consultation history lookup, and FINISHED/CANCELED recorded through the
 * canonical terminal receipt (the same path as the history worker). Anything
 * ambiguous leaves the session untouched. Never throws.
 */
export async function confirmEmergencySessionWithHistory(
  dependencies: {
    service: Service;
    config: { base: string; token: string };
    fetcher?: typeof fetch;
  },
  target: Target,
): Promise<EmergencyRecheckResult> {
  try {
    const receipt = await lookupConsultationHistory(
      dependencies.fetcher ?? fetch,
      dependencies.config,
      {
        cpf: target.cpf,
        consultationCode: target.consultationCode,
        attemptCreatedAt: target.createdAt,
      },
    );
    if (receipt.status === "OPEN")
      return { outcome: "OPEN", usageRestored: false, attemptId: target.attemptId };
    if (receipt.status === "NOT_FOUND" || !("receiptHash" in receipt))
      return { ...unverified, reason: "provider_history_not_found" };

    const { data: stored, error: recordError } = await dependencies.service.rpc(
      "eva_clinic_consultation_terminal_record",
      {
        p_attempt_id: target.attemptId,
        p_code: target.consultationCode,
        p_status: receipt.status,
        p_ended_at: receipt.endedAt,
        p_receipt_hash: receipt.receiptHash,
        p_doctor_cpf_hash: receipt.doctorCpfSha256 ?? null,
        p_doctor_crm_hash: receipt.doctorCrmSha256 ?? null,
      },
    );
    const record =
      stored && typeof stored === "object" ? (stored as Record<string, unknown>) : null;
    if (
      recordError ||
      record?.attemptId !== target.attemptId ||
      record?.status !== receipt.status ||
      record?.externalEffects !== false
    )
      return unverified;
    return { outcome: receipt.status, usageRestored: record.usageRestored === true };
  } catch {
    return unverified;
  }
}
