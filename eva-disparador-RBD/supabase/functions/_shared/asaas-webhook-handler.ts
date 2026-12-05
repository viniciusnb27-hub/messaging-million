import { AsaasInboxReceiptError, receiveAsaasPaymentEvent } from "./asaas-event-inbox.ts";
import {
  isGfSaasPayload,
  parseGfSaasEvent,
  type GfSaasPaymentEvent,
} from "./asaas-webhook-saas.ts";
import { failureLogger, failureReason } from "./failure-log.ts";

// Every non-200 answer is a delivery Asaas will retry (15 in a row pause the
// queue), so each one logs event + reason + status for the health panel.
const fail = failureLogger("asaas-webhook");

export type AsaasWebhookDependencies = {
  authenticate(request: Request): Promise<{ empresaId: string; accountRef: string } | null>;
  service: Parameters<typeof receiveAsaasPaymentEvent>[0];
  /** Fatura SaaS do GestorFlow (gf-saas:): vai ao gestor, nunca ao inbox do financeiro. */
  applySaasEvent(parameters: {
    target_account_ref: string;
    target_event: GfSaasPaymentEvent;
  }): PromiseLike<{ data: unknown; error: unknown }>;
  /** Pause before the single retry of a retryable inbox failure (tests: 0). */
  retryDelayMs?: number;
};

const MAX_BODY_BYTES = 256_000;
const response = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });

async function readBody(request: Request): Promise<unknown> {
  const length = request.headers.get("content-length");
  if (length !== null && (!/^\d+$/.test(length) || Number(length) > MAX_BODY_BYTES)) {
    throw new RangeError("body_limit");
  }
  if (!request.body) throw new SyntaxError("invalid_json");
  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let size = 0;
  try {
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > MAX_BODY_BYTES) {
        await reader.cancel().catch(() => {});
        throw new RangeError("body_limit");
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }
  const bytes = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes));
}

const safeToken = (value: unknown) =>
  typeof value === "string" && /^[A-Za-z0-9_-]{1,100}$/.test(value) ? value : null;

/** Identifiers only (no amounts, customer or URLs) for the ignored-event log. */
function ignoredShape(payload: unknown) {
  const event =
    payload && typeof payload === "object" && !Array.isArray(payload)
      ? (payload as Record<string, unknown>)
      : {};
  const payment =
    event.payment && typeof event.payment === "object" && !Array.isArray(event.payment)
      ? (event.payment as Record<string, unknown>)
      : {};
  return {
    eventId: safeToken(event.id),
    eventType: safeToken(event.event),
    paymentId: safeToken(payment.id),
    paymentStatus: safeToken(payment.status),
  };
}

// Postgres classes 22 (data) and 23 (integrity) and P0002: the same event would
// be refused again, so redelivery only counts towards the queue pause.
const PERMANENT_SAAS_SQLSTATE = /^(2[23][0-9A-Z]{3}|P0002)$/;

async function receiveSaasEvent(
  dependencies: AsaasWebhookDependencies,
  context: { accountRef: string },
  payload: unknown,
): Promise<Response> {
  let event: GfSaasPaymentEvent;
  try {
    event = parseGfSaasEvent(payload);
  } catch {
    console.error(
      JSON.stringify({ event: "asaas_webhook_saas_event_ignored", ...ignoredShape(payload) }),
    );
    return response(200, { status: "IGNORED_UNSUPPORTED", externalEffects: false });
  }
  try {
    const { data, error } = await dependencies.applySaasEvent({
      target_account_ref: context.accountRef,
      target_event: event,
    });
    if (error) {
      const code = String((error as { code?: unknown }).code ?? "");
      if (PERMANENT_SAAS_SQLSTATE.test(code)) {
        fail("asaas_webhook_saas_event_rejected", `rpc_${code.toLowerCase()}`, {
          status: 200,
          message:
            "O banco recusou o evento da fatura SaaS; ele foi confirmado ao Asaas. Confira a fatura pelo id da cobrança.",
          context: { ...ignoredShape(payload) },
        });
        return response(200, { status: "REJECTED_LOGGED", externalEffects: false });
      }
      throw error;
    }
    const status = (data as { status?: unknown } | null)?.status;
    return response(200, { status: safeToken(status), externalEffects: false });
  } catch (error) {
    fail("asaas_webhook_saas_unavailable", failureReason(error, "saas_exception"), {
      status: 503,
      message:
        "Não consegui gravar o evento da fatura SaaS; o Asaas vai reenviar. Confira o banco.",
      context: { event_type: event.eventType },
    });
    return response(503, { error: "webhook_receipt_unavailable" });
  }
}

/** Inbound-only. The injected authenticator owns account/tenant resolution. */
export function createAsaasWebhookHandler(dependencies: AsaasWebhookDependencies) {
  return async (request: Request): Promise<Response> => {
    if (request.method !== "POST") {
      fail("asaas_webhook_rejected", "method_not_allowed", { status: 405 });
      return response(405, { error: "method_not_allowed" });
    }
    let context: Awaited<ReturnType<AsaasWebhookDependencies["authenticate"]>>;
    try {
      context = await dependencies.authenticate(request);
    } catch (error) {
      fail("asaas_webhook_auth_unavailable", failureReason(error, "auth_exception"), {
        status: 503,
      });
      return response(503, { error: "webhook_auth_unavailable" });
    }
    if (!context) {
      fail("asaas_webhook_rejected", "invalid_webhook_auth", { status: 401 });
      return response(401, { error: "invalid_webhook_auth" });
    }
    let payload: unknown;
    try {
      payload = await readBody(request);
    } catch (error) {
      const status = error instanceof RangeError ? 413 : 400;
      fail(
        "asaas_webhook_rejected",
        error instanceof RangeError ? "webhook_body_too_large" : "invalid_webhook_payload",
        { status },
      );
      return response(status, {
        error: error instanceof RangeError ? "webhook_body_too_large" : "invalid_webhook_payload",
      });
    }
    if (isGfSaasPayload(payload)) return receiveSaasEvent(dependencies, context, payload);
    // Asaas counts only HTTP 200 as delivered (its FAQ). Any other answer is
    // retried, and 15 failures in a row pause the account's webhook queue, so
    // one event we cannot use would hold back every later payment.
    try {
      let receipt: Awaited<ReturnType<typeof receiveAsaasPaymentEvent>>;
      try {
        receipt = await receiveAsaasPaymentEvent(dependencies.service, context, payload);
      } catch (error) {
        // One quick second try for a blip (pooler restart, lock timeout). The
        // receive RPC is idempotent by event id, so a stored first try only
        // comes back as a duplicate.
        if (!(error instanceof AsaasInboxReceiptError) || !error.retryable) throw error;
        await new Promise((resolve) => setTimeout(resolve, dependencies.retryDelayMs ?? 250));
        receipt = await receiveAsaasPaymentEvent(dependencies.service, context, payload);
      }
      return response(200, receipt);
    } catch (error) {
      if (error instanceof AsaasInboxReceiptError && !error.retryable) {
        // The database refused this one event (data or identity conflict).
        // Redelivery returns the same refusal, so a 503 would only count
        // towards the 15 failures that pause the queue for every payment.
        // Acknowledge, log the identifiers; the reconciliation re-reads
        // received payments from Asaas.
        fail("asaas_webhook_event_rejected", error.code, {
          status: 200,
          context: { ...ignoredShape(payload) },
        });
        return response(200, { status: "REJECTED_LOGGED", externalEffects: false });
      }
      if (error instanceof TypeError && error.message === "invalid_asaas_payment_event") {
        // Authenticated, but not a payment event this inbox stores (another
        // event family, RECEIVED_IN_CASH, an unexpected field). Nothing is
        // posted; the line below is the operator's trail to reconcile it.
        console.error(
          JSON.stringify({ event: "asaas_webhook_event_ignored", ...ignoredShape(payload) }),
        );
        return response(200, { status: "IGNORED_UNSUPPORTED", externalEffects: false });
      }
      // Nothing was stored (database or connection down): 503 so Asaas keeps
      // the event and redelivers it.
      fail("asaas_webhook_receipt_unavailable", failureReason(error, "receipt_exception"), {
        status: 503,
        context: { event_type: ignoredShape(payload).eventType },
      });
      return response(503, { error: "webhook_receipt_unavailable" });
    }
  };
}
