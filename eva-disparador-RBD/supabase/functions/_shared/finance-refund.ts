import { asaasApiBaseUrl } from "./asaas-environment.ts";
import type { FetchLike } from "./finance-patient-subscription.ts";

/**
 * Adaptador do estorno no Asaas (20261031236100). Só duas chamadas:
 * - POST /payments/{id}/refund, uma vez por pedido aprovado (nunca repetido às cegas);
 * - GET /payments/{id}, para conferir um resultado incerto.
 * Nada de token, CPF, nome ou corpo do provedor em log ou erro: só um código estável.
 */
export type RefundOutcome = "REFUNDED" | "FAILED" | "UNKNOWN";

export type RefundResult = {
  outcome: RefundOutcome;
  /** Status do pagamento no Asaas (ex.: REFUNDED, REFUND_REQUESTED), quando houver. */
  providerStatus: string | null;
  /** Código estável para o registro, quando não deu certo. */
  errorCode: string | null;
};

const PAYMENT_ID = /^[A-Za-z0-9_-]{1,100}$/;
/** Status do Asaas que provam que o estorno foi aceito (o dinheiro sai pelo Asaas). */
const REFUNDED_STATUSES = new Set(["REFUNDED", "REFUND_REQUESTED", "REFUND_IN_PROGRESS"]);

function providerStatusOf(value: unknown): string | null {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  const status = (value as Record<string, unknown>).status;
  return typeof status === "string" && /^[A-Z_]{1,40}$/.test(status) ? status : null;
}

async function readBody(response: Response): Promise<unknown> {
  try {
    const text = await response.text();
    if (text.length > 1_048_576) return null;
    return JSON.parse(text);
  } catch {
    return null;
  }
}

function headers(token: string) {
  return {
    accept: "application/json",
    "content-type": "application/json",
    access_token: token,
  };
}

/** Pede o estorno (total ou parcial). Recusa do Asaas (400/404/422) = nada foi feito. */
export async function issueAsaasRefund(
  input: {
    token: string;
    paymentId: string;
    amountCents: number;
    fullRefund: boolean;
    description: string;
  },
  fetcher: FetchLike = fetch,
): Promise<RefundResult> {
  if (
    !PAYMENT_ID.test(input.paymentId) ||
    !Number.isSafeInteger(input.amountCents) ||
    input.amountCents <= 0 ||
    !input.token
  )
    return { outcome: "FAILED", providerStatus: null, errorCode: "refund_invalid_input" };
  let url: string;
  try {
    url = `${asaasApiBaseUrl()}/payments/${encodeURIComponent(input.paymentId)}/refund`;
  } catch {
    return { outcome: "FAILED", providerStatus: null, errorCode: "refund_environment_invalid" };
  }
  let response: Response;
  try {
    response = await fetcher(url, {
      method: "POST",
      redirect: "error",
      signal: AbortSignal.timeout(15_000),
      headers: headers(input.token),
      body: JSON.stringify({
        // Estorno total: sem valor (o Asaas devolve tudo). Parcial: o valor em reais.
        ...(input.fullRefund ? {} : { value: input.amountCents / 100 }),
        description: input.description.slice(0, 200),
      }),
    });
  } catch {
    // A requisição pode ter chegado ao Asaas: só um GET decide depois.
    return { outcome: "UNKNOWN", providerStatus: null, errorCode: "refund_unavailable" };
  }
  if ([400, 404, 422].includes(response.status))
    return { outcome: "FAILED", providerStatus: null, errorCode: "refund_rejected" };
  if (!response.ok)
    return { outcome: "UNKNOWN", providerStatus: null, errorCode: "refund_unavailable" };
  const status = providerStatusOf(await readBody(response));
  // Parcial: o Asaas aceita (2xx) e o pagamento continua RECEIVED/CONFIRMED; o aceite é a prova.
  if (!input.fullRefund || (status && REFUNDED_STATUSES.has(status)))
    return { outcome: "REFUNDED", providerStatus: status, errorCode: null };
  return { outcome: "UNKNOWN", providerStatus: status, errorCode: "refund_status_unexpected" };
}

/** Estornos já feitos num pagamento (GET /payments/{id}/refunds), em centavos. */
function refundValues(value: unknown): number[] {
  if (!value || typeof value !== "object" || Array.isArray(value)) return [];
  const data = (value as Record<string, unknown>).data;
  if (!Array.isArray(data)) return [];
  return data.flatMap((item) => {
    if (!item || typeof item !== "object") return [];
    const refund = item as Record<string, unknown>;
    const status = typeof refund.status === "string" ? refund.status : "";
    if (["CANCELLED", "FAILED"].includes(status) || typeof refund.value !== "number") return [];
    const cents = Math.round(refund.value * 100);
    return Number.isSafeInteger(cents) && cents > 0 ? [cents] : [];
  });
}

/** Só leitura: confere um estorno incerto pelo status do pagamento. */
export async function readAsaasRefundState(
  input: { token: string; paymentId: string; fullRefund: boolean; amountCents?: number },
  fetcher: FetchLike = fetch,
): Promise<RefundResult> {
  if (!PAYMENT_ID.test(input.paymentId) || !input.token)
    return { outcome: "UNKNOWN", providerStatus: null, errorCode: "refund_invalid_input" };
  let response: Response;
  try {
    response = await fetcher(
      `${asaasApiBaseUrl()}/payments/${encodeURIComponent(input.paymentId)}`,
      {
        redirect: "error",
        signal: AbortSignal.timeout(15_000),
        headers: headers(input.token),
      },
    );
  } catch {
    return { outcome: "UNKNOWN", providerStatus: null, errorCode: "refund_unavailable" };
  }
  if (!response.ok)
    return { outcome: "UNKNOWN", providerStatus: null, errorCode: "refund_unavailable" };
  const status = providerStatusOf(await readBody(response));
  // Total: o status do pagamento prova.
  if (input.fullRefund && status && REFUNDED_STATUSES.has(status))
    return { outcome: "REFUNDED", providerStatus: status, errorCode: null };
  // Parcial: o pagamento continua RECEIVED/CONFIRMED; confere pela lista de estornos, pelo valor.
  if (!input.fullRefund && typeof input.amountCents === "number") {
    try {
      const listed = await fetcher(
        `${asaasApiBaseUrl()}/payments/${encodeURIComponent(input.paymentId)}/refunds`,
        { redirect: "error", signal: AbortSignal.timeout(15_000), headers: headers(input.token) },
      );
      if (listed.ok && refundValues(await readBody(listed)).includes(input.amountCents))
        return { outcome: "REFUNDED", providerStatus: status, errorCode: null };
    } catch {
      // segue incerto; o aprovador pode fechar o pedido depois de conferir no Asaas
    }
  }
  return {
    outcome: "UNKNOWN",
    providerStatus: status,
    errorCode: input.fullRefund ? "refund_not_confirmed" : "refund_partial_needs_review",
  };
}
