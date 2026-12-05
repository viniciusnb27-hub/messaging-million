import { normalizeAsaasPaymentEvent } from "./asaas-payment-event.ts";

type InboxService = {
  rpc(
    name: string,
    parameters: Record<string, unknown>,
  ): PromiseLike<{ data: unknown; error: unknown }>;
};

export type AsaasInboxReceipt = {
  id: string;
  // ALREADY_RECEIVED: Asaas delivers at least once, so the same event id comes
  // back after the worker already processed or held it. It must still be
  // acknowledged, or Asaas retries it and pauses the whole webhook queue.
  status: "PENDING_PROCESSING" | "ALREADY_RECEIVED";
  duplicate: boolean;
  externalEffects: false;
};

/**
 * Why the inbox did not store an event. `retryable` decides the HTTP answer:
 * true (database or connection unavailable, nothing stored) keeps the 503 so
 * Asaas redelivers; false (the database refused this one event: data or
 * identity conflict) is permanent, and a 503 would only be retried until
 * Asaas pauses the whole queue (15 in a row, 23/10/2026).
 */
export class AsaasInboxReceiptError extends Error {
  constructor(
    readonly code: string,
    readonly retryable: boolean,
  ) {
    super("asaas_inbox_receipt_failed");
  }
}

// Postgres classes 22 (data exception) and 23 (integrity constraint) are the
// receive RPC refusing this event's content; every other failure (connection,
// timeout, permission, missing function, malformed receipt) is systemic.
const PERMANENT_SQLSTATE = /^2[23][0-9A-Z]{3}$/;

function receiptError(error: unknown): AsaasInboxReceiptError {
  const code =
    error && typeof error === "object" && typeof (error as { code?: unknown }).code === "string"
      ? (error as { code: string }).code
      : "";
  const safe = /^[0-9A-Z]{5}$|^PGRST\d{3}$/.test(code) ? code.toLowerCase() : "unknown";
  return new AsaasInboxReceiptError(`rpc_${safe}`, !PERMANENT_SQLSTATE.test(code));
}

// IGNORED (Trem 47, 20261031230200): evento informativo já registrado; a reentrega é só duplicata.
const storedStatuses = new Set([
  "PENDING_PROCESSING",
  "PROCESSING",
  "PROCESSED",
  "HELD",
  "IGNORED",
]);

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** Context must come from server-side webhook authentication/account mapping. */
export async function receiveAsaasPaymentEvent(
  service: InboxService,
  context: { empresaId: string; accountRef: string },
  payload: unknown,
): Promise<AsaasInboxReceipt> {
  if (
    !context ||
    typeof context.empresaId !== "string" ||
    !uuid.test(context.empresaId) ||
    typeof context.accountRef !== "string" ||
    context.accountRef.length === 0 ||
    context.accountRef.length > 255 ||
    /\s/.test(context.accountRef) ||
    [...context.accountRef].some(
      (character) => character.charCodeAt(0) < 32 || character.charCodeAt(0) === 127,
    )
  ) {
    throw new TypeError("invalid_asaas_inbox_context");
  }
  const event = normalizeAsaasPaymentEvent(payload);
  try {
    const { data, error } = await service.rpc("eva_finance_asaas_event_receive", {
      p_empresa_id: context.empresaId,
      p_account_ref: context.accountRef,
      p_event: event,
    });
    if (error) throw receiptError(error);
    if (!data || typeof data !== "object" || Array.isArray(data)) {
      throw new AsaasInboxReceiptError("receipt_invalid", true);
    }
    const receipt = data as Record<string, unknown>;
    if (
      typeof receipt.id !== "string" ||
      !uuid.test(receipt.id) ||
      typeof receipt.duplicate !== "boolean" ||
      (receipt.duplicate
        ? typeof receipt.status !== "string" || !storedStatuses.has(receipt.status)
        : receipt.status !== "PENDING_PROCESSING") ||
      receipt.externalEffects !== false
    ) {
      throw new AsaasInboxReceiptError("receipt_invalid", true);
    }
    // Return an allowlisted receipt, never a financial success or raw DB output.
    return {
      id: receipt.id,
      status: receipt.duplicate ? "ALREADY_RECEIVED" : "PENDING_PROCESSING",
      duplicate: receipt.duplicate,
      externalEffects: false,
    };
  } catch (error) {
    if (error instanceof AsaasInboxReceiptError) throw error;
    // A thrown fetch/network error never reached the inbox.
    throw new AsaasInboxReceiptError("transport_error", true);
  }
}
