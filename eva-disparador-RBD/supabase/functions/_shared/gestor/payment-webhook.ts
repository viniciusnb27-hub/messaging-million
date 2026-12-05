// Handler HTTP comum dos webhooks de provedor de cobrança do GestorFlow.
//
// Fluxo igual para todo provedor: limite de corpo, interpretação pelo adapter,
// evento fora do Flow descartado sem gravar, credencial enviada conferida no SQL
// contra o Vault da organização, inbox idempotente e resposta rápida; a baixa é
// assíncrona no integration-worker (adapter.settle). Nenhum token ou chave é
// registrado em log, devolvido em resposta ou gravado no inbox. Não existe
// fallback de credencial por variável de ambiente.

import { corsHeaders, jsonResponse } from "./http.ts";
import type {
  PaymentProviderAdapter,
  PaymentWebhookAdapter,
  ServiceClientLike,
} from "./payment-gateway-core.ts";

export type PaymentWebhookAuthentication =
  | "AUTHENTICATED"
  | "UNAUTHENTICATED"
  | "UNAVAILABLE"
  | "UNKNOWN_ORGANIZATION";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * Só a credencial da organização (Vault, via SQL) autentica. Sem credencial
 * cadastrada ou sem organização na referência: indisponível (503), nunca uma
 * credencial de ambiente (no projeto da EVA ela é a da própria EVA/MobiMedical).
 */
export async function authenticatePaymentWebhook(input: {
  suppliedCredential: string | null;
  organizationId: string | null;
  verify: (organizationId: string, supplied: string) => ReturnType<PaymentWebhookAdapter["verify"]>;
}): Promise<PaymentWebhookAuthentication> {
  if (!input.suppliedCredential) return "UNAUTHENTICATED";
  if (input.organizationId !== null) {
    if (!UUID.test(input.organizationId)) return "UNAUTHENTICATED";
    const verification = await input.verify(input.organizationId, input.suppliedCredential);
    if (verification === "UNKNOWN_ORGANIZATION") return "UNKNOWN_ORGANIZATION";
    if (verification === "MATCH") return "AUTHENTICATED";
    if (verification === "MISMATCH") return "UNAUTHENTICATED";
  }
  // NOT_CONFIGURED ou sem organização: indisponível.
  return "UNAVAILABLE";
}

async function readBody(request: Request, maxBodyBytes: number): Promise<unknown> {
  const length = request.headers.get("content-length");
  if (length !== null && (!/^\d+$/.test(length) || Number(length) > maxBodyBytes)) {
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
      if (size > maxBodyBytes) {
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

const noStore = { "cache-control": "no-store" };

/** Handler HTTP: autentica, grava no inbox e responde 200 rápido. A baixa é assíncrona. */
export function createPaymentWebhookHandler(
  provider: PaymentProviderAdapter,
  client: ServiceClientLike,
) {
  const webhook = provider.webhook;
  if (!webhook) throw new Error(`Provider ${provider.code} has no webhook.`);
  const logPrefix = `${provider.code.toLowerCase()}_webhook`;
  let unroutedEvents = 0;

  return async (request: Request): Promise<Response> => {
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: { ...corsHeaders, ...noStore } });
    }
    if (request.method !== "POST") {
      return jsonResponse({ error: "method_not_allowed" }, 405, noStore);
    }
    let parsed: ReturnType<typeof webhook.parse>;
    try {
      parsed = webhook.parse(await readBody(request, webhook.maxBodyBytes));
    } catch (error) {
      return error instanceof RangeError
        ? jsonResponse({ error: "webhook_body_too_large" }, 413, noStore)
        : jsonResponse({ error: "invalid_webhook_payload" }, 400, noStore);
    }

    // Fora do Flow: 200 sem autenticar contra organização, sem gravar e sem
    // processar. Só um contador mínimo no log, sem PII nem ids.
    if (parsed.kind === "UNROUTED") {
      unroutedEvents += 1;
      console.info(`${logPrefix}_unrouted reason=${parsed.reason} count=${unroutedEvents}`);
      return jsonResponse({ accepted: true, duplicate: false, ignored: true }, 200, noStore);
    }

    const suppliedCredential = webhook.readCredential(request);
    if (!suppliedCredential) {
      return jsonResponse({ error: "invalid_webhook_auth" }, 401, noStore);
    }

    let authentication: PaymentWebhookAuthentication;
    try {
      authentication = await authenticatePaymentWebhook({
        suppliedCredential,
        organizationId: parsed.organizationId,
        verify: (organizationId, supplied) => webhook.verify(client, organizationId, supplied),
      });
    } catch {
      authentication = "UNAVAILABLE";
    }
    if (authentication === "UNAVAILABLE" || parsed.organizationId === null) {
      return jsonResponse({ error: "webhook_auth_unavailable" }, 503, noStore);
    }
    if (authentication === "UNAUTHENTICATED") {
      return jsonResponse({ error: "invalid_webhook_auth" }, 401, noStore);
    }
    // Organização da referência não existe: nada é gravado.
    if (authentication === "UNKNOWN_ORGANIZATION") {
      console.info(`${logPrefix}_unknown_organization`);
      return jsonResponse({ accepted: true, duplicate: false, ignored: true }, 200, noStore);
    }

    // Confere a cobrança na API do provedor antes de gravar (e de qualquer baixa).
    let event = parsed.event;
    if (webhook.confirm) {
      let confirmation: Awaited<ReturnType<NonNullable<typeof webhook.confirm>>>;
      try {
        confirmation = await webhook.confirm(client, parsed.organizationId, event);
      } catch {
        return jsonResponse(
          { error: `${provider.code.toLowerCase()}_payment_check_unavailable` },
          503,
          noStore,
        );
      }
      if (!confirmation.ok) {
        // A API não confirma o evento: nada é gravado. Log sem ids nem PII.
        console.info(`${logPrefix}_unconfirmed reason=${confirmation.reason}`);
        return jsonResponse({ accepted: true, duplicate: false, ignored: true }, 200, noStore);
      }
      event = confirmation.event;
    }

    try {
      const receipt = await webhook.receive(client, parsed.organizationId, event);
      return jsonResponse(
        { accepted: true, duplicate: receipt.duplicate, ignored: receipt.ignored },
        200,
        noStore,
      );
    } catch {
      return jsonResponse({ error: "webhook_receipt_unavailable" }, 503, noStore);
    }
  };
}
