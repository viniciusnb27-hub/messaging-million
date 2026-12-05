import { sha256Hex as sha256 } from "./hash.ts";
import type {
  CancelEmergencyConsultationInput,
  CancelEmergencyConsultationResult,
} from "./mobmedical.ts";
import {
  confirmEmergencySessionWithHistory,
  validTarget,
  type EmergencyHistoryTarget,
} from "./clinic-emergency-session-recheck.ts";

type Service = {
  rpc(name: string, input: Record<string, unknown>): PromiseLike<{ data: unknown; error: unknown }>;
};
type Config = { base: string; token: string };

/**
 * What the patient's "Encerrar consulta" ended in:
 * - CANCELED: the clinic ended the queue entry (or it was already abandoned) and
 *   EVA closed the session through the canonical terminal receipt;
 * - ALREADY_ENDED: the session was already closed (another tab, the history
 *   check, an expiry) or the provider history proved it ended;
 * - IN_CARE: a professional is already attending (provider 409, or 200 with a
 *   status of a visit under way); nothing changed;
 * - NOT_OPEN: EVA has no open video visit for this person; nothing changed;
 * - UNAVAILABLE: ending here is off (flag eva.clinic_patient_cancel_pa, or
 *   eva.clinic_staff_cancel_pa for STAFF) or not
 *   allowed for this visit (old free 207 visit); the provider is not called;
 * - NOT_CONFIRMED: the end could not be proven (provider 400/404 without history
 *   proof, a session still being created, a scope EVA cannot close); nothing changed.
 */
export type EmergencyCancelOutcome =
  | "CANCELED"
  | "ALREADY_ENDED"
  | "IN_CARE"
  | "NOT_OPEN"
  | "UNAVAILABLE"
  | "NOT_CONFIRMED";

export type EmergencyCancelResult = {
  outcome: EmergencyCancelOutcome;
  /** Stable reason code for the function log; no personal data. */
  reason: string;
  providerInvoked: boolean;
  usageRestored: boolean;
  /** CANCELED only: the session's right still holds and has a use for a new visit. */
  newVisitAvailable: boolean;
};

/**
 * Nothing is known to have changed in EVA (provider timeout/5xx/network, or the
 * local receipt could not be written): the patient may simply try again, since
 * both the provider endpoint and the local close are idempotent.
 */
export class EmergencyCancelRetryableError extends Error {
  constructor(
    readonly reason: string,
    readonly providerInvoked: boolean,
  ) {
    super(reason);
    this.name = "EmergencyCancelRetryableError";
  }
}

const REASON = /^[a-z_]{1,60}$/;

function safeReason(value: unknown, fallback: string) {
  return typeof value === "string" && REASON.test(value) ? value : fallback;
}

function lower(value: string) {
  return safeReason(value.toLowerCase(), "unknown");
}

/**
 * The receipt of a provider-confirmed queue abandonment. It has the same shape
 * as the history receipt of a canceled visit without clinical times
 * (clinic-consultation-history.ts), so a history check racing this close writes
 * an identical, idempotent receipt instead of a conflicting one.
 */
export function abandonmentReceiptHash(cpf: string, consultationCode: string, status: string) {
  return sha256(JSON.stringify([cpf, consultationCode, status, null]));
}

const UNAVAILABLE_REASONS = new Set(["feature_disabled", "trial_not_cancelable"]);
// A consultation the provider says it did not cancel because it is under way.
// Statuses outside this list (and FINISHED) only count with history proof.
const IN_CARE_STATUSES = new Set([
  "IN_PROGRESS",
  "STARTED",
  "IN_CARE",
  "IN_SERVICE",
  "ATTENDING",
  "ONGOING",
]);

type CancelScope = {
  actorUserId: string;
  empresaId: string;
  productId: string;
  beneficiaryClientId: string;
};

/**
 * Who asks: the patient or their guardian (PATIENT, the default, PR #999) or a staff
 * member with clinic.pa.cancel in the CRM (STAFF, 20261031232910). Each actor has its
 * own pair of service_role RPCs; the outcome handling below is the same for both.
 */
export type CancelActor = "PATIENT" | "STAFF";
type ActorScope = CancelScope & { actor?: CancelActor };
/** STAFF sends the reason it typed (10 to 300 characters, checked again in SQL). */
export type CancelRequest = CancelScope &
  ({ actor?: "PATIENT" } | { actor: "STAFF"; reason: string });

const RPC = {
  PATIENT: {
    target: "eva_clinic_emergency_session_cancel_target",
    close: "eva_clinic_emergency_session_cancel_close",
  },
  STAFF: {
    target: "eva_clinic_emergency_session_staff_cancel_target",
    close: "eva_clinic_emergency_session_staff_cancel_close",
  },
} as const;

type TargetRead =
  | { session: EmergencyHistoryTarget }
  | { session: null; outcome: EmergencyCancelOutcome; reason: string };

/**
 * The open session this actor may end, read server-side for the authorized scope.
 * Only a PAID session is ever a target: ending the old free 207 visit would count
 * it as used (TRIAL_TERMINAL), so it is refused here as well as in SQL.
 */
async function readCancelTarget(
  service: Service,
  config: Config,
  scope: ActorScope,
): Promise<TargetRead> {
  const { data, error } = await service.rpc(RPC[scope.actor ?? "PATIENT"].target, {
    p_actor_user_id: scope.actorUserId,
    p_empresa_id: scope.empresaId,
    p_product_id: scope.productId,
    p_beneficiary_client_id: scope.beneficiaryClientId,
  });
  if (error || !data || typeof data !== "object" || Array.isArray(data))
    throw new EmergencyCancelRetryableError("cancel_target_rpc_failed", false);
  const target = (data as { target?: unknown }).target;
  if (target === null) {
    const reason = safeReason((data as { reason?: unknown }).reason, "no_target");
    return {
      session: null,
      reason,
      outcome:
        reason === "no_open_session"
          ? "NOT_OPEN"
          : UNAVAILABLE_REASONS.has(reason)
            ? "UNAVAILABLE"
            : "NOT_CONFIRMED",
    };
  }
  if (!validTarget(target, scope, config.base))
    return { session: null, outcome: "NOT_CONFIRMED", reason: "cancel_target_invalid" };
  if ((target as { accessKind?: unknown }).accessKind !== "PAID")
    return { session: null, outcome: "UNAVAILABLE", reason: "trial_not_cancelable" };
  return { session: target };
}

/**
 * Whether the portal (or the CRM, for STAFF) may offer ending the visit for this
 * scope right now: the actor's flag is on, the actor may end it (the patient or their
 * guardian; or staff with clinic.pa.cancel in the same company), and the open session
 * is a PAID one. Read-only; never calls the provider.
 */
export async function emergencyCancelAvailability(
  dependencies: { service: Service; config: Config },
  scope: ActorScope,
): Promise<{ available: boolean; reason: string }> {
  const read = await readCancelTarget(dependencies.service, dependencies.config, scope);
  return read.session
    ? { available: true, reason: "cancel_available" }
    : { available: false, reason: read.reason };
}

function result(
  outcome: EmergencyCancelOutcome,
  reason: string,
  providerInvoked: boolean,
  extra: { usageRestored?: boolean; newVisitAvailable?: boolean } = {},
): EmergencyCancelResult {
  return {
    outcome,
    reason,
    providerInvoked,
    usageRestored: extra.usageRestored === true,
    newVisitAvailable: extra.newVisitAvailable === true,
  };
}

/**
 * The patient ends their own open PA, or staff ends a patient's (actor STAFF). The
 * consultation code is read from EVA's open session for the authorized scope, never
 * from the request. Credits and entitlements follow the existing terminal path only:
 * no rule is added here.
 */
export async function cancelOpenEmergencySession(
  dependencies: {
    service: Service;
    config: Config;
    cancel: (
      input: CancelEmergencyConsultationInput,
      config: Config,
    ) => Promise<CancelEmergencyConsultationResult>;
    fetcher?: typeof fetch;
  },
  scope: CancelRequest,
): Promise<EmergencyCancelResult> {
  const read = await readCancelTarget(dependencies.service, dependencies.config, scope);
  if (!read.session) return result(read.outcome, read.reason, false);
  const session = read.session;

  let answer: CancelEmergencyConsultationResult;
  try {
    answer = await dependencies.cancel(
      { consultation_code: session.consultationCode },
      dependencies.config,
    );
  } catch (providerError) {
    const status =
      providerError && typeof providerError === "object" && "status" in providerError
        ? Number((providerError as { status: unknown }).status)
        : NaN;
    throw new EmergencyCancelRetryableError(
      Number.isInteger(status) && status > 0 ? `provider_http_${status}` : "provider_unavailable",
      true,
    );
  }

  if (answer.outcome === "IN_CARE") return result("IN_CARE", "provider_in_care", true);
  // 200 canceled=false with a status of a visit under way: same as the 409.
  if (answer.outcome === "ENDED" && !answer.canceled && IN_CARE_STATUSES.has(answer.status))
    return result("IN_CARE", `provider_status_${lower(answer.status)}`, true);

  if (
    answer.outcome === "ENDED" &&
    (answer.status === "ABANDONED" || answer.status === "CANCELED")
  ) {
    const closeInput: Record<string, unknown> = {
      p_actor_user_id: scope.actorUserId,
      p_attempt_id: session.attemptId,
      p_code: session.consultationCode,
      p_provider_status: answer.status,
      p_provider_canceled: answer.canceled,
      p_receipt_hash: await abandonmentReceiptHash(
        session.cpf,
        session.consultationCode,
        answer.status,
      ),
    };
    if (scope.actor === "STAFF") closeInput.p_reason = scope.reason;
    const { data: closedData, error: closeError } = await dependencies.service.rpc(
      RPC[scope.actor ?? "PATIENT"].close,
      closeInput,
    );
    const closed =
      closedData && typeof closedData === "object" && !Array.isArray(closedData)
        ? (closedData as Record<string, unknown>)
        : null;
    if (closeError || !closed || closed.attemptId !== session.attemptId)
      throw new EmergencyCancelRetryableError("cancel_close_failed", true);
    if (closed.status === "CANCELED")
      return result(
        "CANCELED",
        closed.alreadyClosed === true
          ? "session_already_canceled"
          : answer.canceled
            ? "provider_canceled"
            : "provider_already_abandoned",
        true,
        {
          usageRestored: closed.usageRestored === true,
          newVisitAvailable: closed.alreadyClosed !== true && closed.newVisitAvailable === true,
        },
      );
    if (closed.alreadyClosed === true && typeof closed.status === "string")
      return result("ALREADY_ENDED", `session_${lower(closed.status)}`, true);
    throw new EmergencyCancelRetryableError("cancel_close_unconfirmed", true);
  }

  // FINISHED, an unexpected status, or provider 400/404: only the existing
  // provider-history proof may close the session (and apply its own rules).
  const providerReason =
    answer.outcome === "ENDED"
      ? `provider_status_${lower(answer.status)}`
      : `provider_${lower(answer.outcome)}`;
  const proof = await confirmEmergencySessionWithHistory(
    {
      service: dependencies.service,
      config: dependencies.config,
      ...(dependencies.fetcher ? { fetcher: dependencies.fetcher } : {}),
    },
    session,
  );
  if (proof.outcome === "FINISHED" || proof.outcome === "CANCELED")
    return result("ALREADY_ENDED", `${providerReason}_history_${lower(proof.outcome)}`, true, {
      usageRestored: proof.usageRestored,
    });
  return result("NOT_CONFIRMED", `${providerReason}_history_${lower(proof.outcome)}`, true);
}
