import { gestorServe } from "../_shared/gestor/serve.ts";
import { decryptJson } from "../_shared/gestor/crypto.ts";
import {
  buildTextMessage,
  EvaMessageError,
  type EvaMessagesConfig,
  type EvaSendOutcome,
  outcomeRecord,
  resolveEvaMessagesConfig,
  sendEvaMessage,
} from "../_shared/gestor/eva-messages.ts";
import { hmacSha256 } from "../_shared/gestor/hmac.ts";
import { errorResponse, jsonResponse, requestId } from "../_shared/gestor/http.ts";
import { serviceClient } from "../_shared/gestor/supabase.ts";

function retryAt(attempts: number): string {
  const seconds = Math.min(3600, 15 * 2 ** Math.min(attempts, 8));
  return new Date(Date.now() + seconds * 1000).toISOString();
}

// Envio desligado ou sem configuração: a mensagem volta para a fila sem gastar
// tentativa e é olhada de novo daqui a 15 minutos.
const HOLD_MINUTES = 15;

type Client = ReturnType<typeof serviceClient>;
type Message = Record<string, unknown> & {
  id: string;
  organization_id: string;
  metadata?: Record<string, unknown> | null;
};

/** Estado final gravado em notification_messages (e em notification_attempts). */
type FinalStatus = "SENT" | "SIMULATED" | "REJECTED" | "SUPPRESSED" | "DELIVERY_UNKNOWN";

interface AdapterResult {
  provider: string;
  externalId: string;
  response: Record<string, unknown>;
}

/**
 * SMS e IN_APP não saem pela EVA: continuam no adaptador antigo.
 * GESTOR_NOTIFICATION_MODE=fake (padrão) não chama a rede e devolve null (simulado).
 */
async function deliverViaAdapter(
  message: Record<string, unknown>,
  destination: string,
  mode: string,
): Promise<AdapterResult | null> {
  if (mode === "fake") return null;
  const endpoint = Deno.env.get("GESTOR_NOTIFICATION_ADAPTER_ENDPOINT");
  const secret = Deno.env.get("GESTOR_NOTIFICATION_ADAPTER_SECRET");
  if (!endpoint || !secret) throw new Error("Notification adapter is not configured.");
  const body = JSON.stringify({
    idempotencyKey: message.idempotency_key,
    channel: message.channel,
    destination,
    subject: message.subject,
    bodyText: message.body_text,
    bodyHtml: message.body_html,
    metadata: message.metadata,
  });
  const signature = await hmacSha256(secret, new TextEncoder().encode(body));
  const response = await fetch(endpoint, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-yatta-signature": signature,
      "idempotency-key": String(message.idempotency_key),
    },
    body,
    signal: AbortSignal.timeout(15_000),
  });
  if (!response.ok) throw new Error(`Notification adapter returned HTTP ${response.status}.`);
  const providerResponse = (await response.json()) as Record<string, unknown>;
  return {
    provider: "ADAPTER",
    externalId: String(
      providerResponse.externalId ?? providerResponse.id ?? `notification_${String(message.id)}`,
    ),
    response: providerResponse,
  };
}

async function tenantSlugFor(
  client: Client,
  cache: Map<string, string | null>,
  organizationId: string,
): Promise<string | null> {
  if (cache.has(organizationId)) return cache.get(organizationId) ?? null;
  const { data, error } = await client
    .from("platform_tenants")
    .select("slug")
    .eq("organization_id", organizationId)
    .maybeSingle();
  if (error) throw error;
  const slug = data?.slug ? String(data.slug).toLowerCase() : null;
  cache.set(organizationId, slug);
  return slug;
}

/** Devolve para a fila sem contar tentativa. Nada saiu e nada é marcado como enviado. */
async function holdInQueue(client: Client, message: Message, reason: string): Promise<void> {
  const metadata = (message.metadata ?? {}) as Record<string, unknown>;
  const { error } = await client
    .from("notification_messages")
    .update({
      status: "QUEUED",
      scheduled_at: new Date(Date.now() + HOLD_MINUTES * 60_000).toISOString(),
      metadata: {
        ...metadata,
        attempts: Math.max(Number(metadata.attempts ?? 1) - 1, 0),
        lastError: reason,
      },
      updated_at: new Date().toISOString(),
    })
    .eq("id", message.id);
  if (error) throw error;
}

async function recordFinal(
  client: Client,
  message: Message,
  attempts: number,
  input: {
    status: FinalStatus;
    provider: string;
    externalId: string | null;
    response: Record<string, unknown>;
    errorCode?: string | null;
    errorMessage?: string | null;
  },
): Promise<void> {
  const now = new Date().toISOString();
  const { error: attemptError } = await client.from("notification_attempts").insert({
    organization_id: message.organization_id,
    notification_message_id: message.id,
    attempt_number: attempts,
    provider: input.provider,
    response_payload: input.response,
    status: input.status,
    error_code: input.errorCode ?? null,
    error_message: input.errorMessage ?? null,
    attempted_at: now,
  });
  if (attemptError) throw attemptError;
  const metadata = (message.metadata ?? {}) as Record<string, unknown>;
  const { error: updateError } = await client
    .from("notification_messages")
    .update({
      status: input.status,
      provider: input.provider,
      external_id: input.externalId,
      // Só "Enviado" tem data de envio. "Entregue" fica para um aviso de
      // entrega do provedor, que ainda não existe.
      sent_at: input.status === "SENT" ? now : null,
      delivered_at: null,
      metadata:
        input.status === "SENT" || input.status === "SIMULATED"
          ? metadata
          : { ...metadata, lastError: input.errorMessage ?? input.status },
      updated_at: now,
    })
    .eq("id", message.id);
  if (updateError) throw updateError;
}

const FINAL_BY_OUTCOME: Record<Exclude<EvaSendOutcome["kind"], "RETRY">, FinalStatus> = {
  SENT: "SENT",
  REJECTED: "REJECTED",
  SUPPRESSED: "SUPPRESSED",
  UNKNOWN: "DELIVERY_UNKNOWN",
};

class RetryableDelivery extends Error {
  constructor(
    message: string,
    public readonly response: Record<string, unknown>,
  ) {
    super(message);
  }
}

/** WhatsApp e e-mail pela EVA (contrato super-gestor-messages). */
async function deliverViaEva(
  client: Client,
  config: EvaMessagesConfig,
  tenantCache: Map<string, string | null>,
  message: Message,
  attempts: number,
  encryptionKey: string,
): Promise<string> {
  if (config.mode === "off") {
    await holdInQueue(client, message, "Envio pela EVA desligado (GESTOR_EVA_MESSAGES_MODE=off).");
    return "HELD";
  }
  if (config.mode === "unconfigured") {
    await holdInQueue(client, message, `Envio pela EVA não configurado: ${config.reason}`);
    return "HELD";
  }
  if (config.mode === "fake") {
    await recordFinal(client, message, attempts, {
      status: "SIMULATED",
      provider: "EVA_FAKE",
      externalId: null,
      response: { simulated: true, sent: false },
    });
    return "SIMULATED";
  }

  const tenantSlug = await tenantSlugFor(client, tenantCache, message.organization_id);
  if (!tenantSlug) {
    await holdInQueue(client, message, "Empresa sem tenant cadastrado para a EVA.");
    return "HELD";
  }
  const destinationPayload = await decryptJson(
    String(message.destination_ciphertext),
    encryptionKey,
  );
  const destination = String(destinationPayload.value ?? destinationPayload.destination ?? "");
  if (!destination) throw new Error("Notification destination is empty.");

  const metadata = (message.metadata ?? {}) as Record<string, unknown>;
  let outcome: EvaSendOutcome;
  try {
    const payload = buildTextMessage({
      tenantSlug,
      organizationId: message.organization_id,
      messageId: message.id,
      // Estável por mensagem: a EVA nunca envia duas vezes a mesma chave.
      idempotencyKey: `notification:${message.id}`,
      channel: String(message.channel),
      category: metadata.source === "COLLECTION_CADENCE" ? "COLLECTION" : "TRANSACTIONAL",
      to: destination,
      text: String(message.body_text ?? ""),
      subject: message.subject ? String(message.subject) : null,
      html: message.body_html ? String(message.body_html) : null,
    });
    outcome = await sendEvaMessage(config, payload);
  } catch (error) {
    if (!(error instanceof EvaMessageError)) throw error;
    outcome = {
      kind: error.retryable ? "RETRY" : "REJECTED",
      httpStatus: null,
      code: "invalid_message",
      message: error.message,
      messageId: null,
      duplicate: false,
      deliveryId: null,
      requestId: null,
    };
  }

  const response = outcomeRecord(outcome);
  if (outcome.kind === "RETRY") {
    throw new RetryableDelivery(
      `${outcome.message}${outcome.code ? ` (${outcome.code})` : ""}`,
      response,
    );
  }
  const status = FINAL_BY_OUTCOME[outcome.kind];
  await recordFinal(client, message, attempts, {
    status,
    provider: "EVA",
    externalId: outcome.messageId ?? outcome.deliveryId,
    response,
    errorCode: status === "SENT" ? null : outcome.code,
    errorMessage: status === "SENT" ? null : outcome.message,
  });
  return status;
}

gestorServe(async (request) => {
  const id = requestId(request);
  try {
    const internalSecret = Deno.env.get("GESTOR_INTERNAL_API_HMAC_SECRET");
    if (!internalSecret || request.headers.get("authorization") !== `Bearer ${internalSecret}`) {
      return jsonResponse({ error: "Unauthorized" }, 401);
    }

    const mode = Deno.env.get("GESTOR_NOTIFICATION_MODE") ?? "fake";
    const evaConfig = resolveEvaMessagesConfig((name) => Deno.env.get(name));
    const encryptionKey = Deno.env.get("GESTOR_DATA_ENCRYPTION_KEY");
    if (!encryptionKey) throw new Error("GESTOR_DATA_ENCRYPTION_KEY is missing.");
    const client = serviceClient();
    const tenantCache = new Map<string, string | null>();
    const workerName = `notification-${crypto.randomUUID()}`;
    const { data: messages, error } = await client.rpc("claim_notification_messages", {
      worker_name: workerName,
      batch_size: 25,
    });
    if (error) throw error;

    const results: Array<{ id: string; status: string }> = [];
    for (const message of (messages ?? []) as Message[]) {
      const attempts = Number(message.metadata?.attempts ?? 1);
      // WhatsApp e e-mail saem pela EVA (decisão do dono). SMS e IN_APP, pelo adaptador.
      const usesEva = message.channel === "WHATSAPP" || message.channel === "EMAIL";
      const providerLabel = usesEva ? "EVA" : mode === "fake" ? "FAKE" : "ADAPTER";
      try {
        // Régua de cobrança: o banco decide na hora do envio (parcela paga,
        // opt-out, janela comercial). DEFER e CANCEL já ficam gravados.
        if (message.metadata?.source === "COLLECTION_CADENCE") {
          const { data: gate, error: gateError } = await client.rpc("collection_message_gate", {
            input: { messageId: message.id },
          });
          if (gateError) throw gateError;
          const decision = String((gate as Record<string, unknown> | null)?.decision ?? "SEND");
          if (decision !== "SEND") {
            results.push({ id: String(message.id), status: decision });
            continue;
          }
        }

        if (usesEva) {
          const status = await deliverViaEva(
            client,
            evaConfig,
            tenantCache,
            message,
            attempts,
            encryptionKey,
          );
          results.push({ id: String(message.id), status });
          continue;
        }

        const destinationPayload = await decryptJson(
          String(message.destination_ciphertext),
          encryptionKey,
        );
        const destination = String(
          destinationPayload.value ?? destinationPayload.destination ?? "",
        );
        if (!destination) throw new Error("Notification destination is empty.");
        const delivery = await deliverViaAdapter(message, destination, mode);
        if (!delivery) {
          // Modo de teste: nada saiu, e a tela mostra "Simulado", nunca "Entregue".
          await recordFinal(client, message, attempts, {
            status: "SIMULATED",
            provider: "FAKE",
            externalId: null,
            response: { simulated: true, sent: false },
          });
          results.push({ id: String(message.id), status: "SIMULATED" });
          continue;
        }
        await recordFinal(client, message, attempts, {
          status: "SENT",
          provider: delivery.provider,
          externalId: delivery.externalId,
          response: delivery.response,
        });
        results.push({ id: String(message.id), status: "SENT" });
      } catch (processingError) {
        // Só falhas que podem melhorar chegam aqui (5xx, 429, rede, banco).
        // Recusas definitivas (4xx) já foram gravadas como REJECTED.
        const reason =
          processingError instanceof Error ? processingError.message : "Notification failed.";
        const terminal = attempts >= 10;
        await client.from("notification_attempts").insert({
          organization_id: message.organization_id,
          notification_message_id: message.id,
          attempt_number: attempts,
          provider: providerLabel,
          status: terminal ? "FAILED" : "RETRY",
          response_payload:
            processingError instanceof RetryableDelivery ? processingError.response : null,
          error_message: reason,
          attempted_at: new Date().toISOString(),
        });
        await client
          .from("notification_messages")
          .update({
            status: "FAILED",
            scheduled_at: terminal ? message.scheduled_at : retryAt(attempts),
            metadata: { ...(message.metadata ?? {}), lastError: reason },
            updated_at: new Date().toISOString(),
          })
          .eq("id", message.id);
        results.push({ id: String(message.id), status: terminal ? "FAILED" : "RETRY" });
      }
    }

    return jsonResponse({ workerName, processed: results.length, results, requestId: id });
  } catch (error) {
    return errorResponse(error, id);
  }
});
