import { gestorServe } from "../_shared/gestor/serve.ts";
import { decryptJson } from "../_shared/gestor/crypto.ts";
import {
  buildAccessCodeMessage,
  EvaMessageError,
  resolveEvaMessagesConfig,
  sendEvaMessage,
} from "../_shared/gestor/eva-messages.ts";
import { hmacSha256 } from "../_shared/gestor/hmac.ts";
import { errorResponse, jsonResponse, requestId } from "../_shared/gestor/http.ts";
import {
  CHARGE_CANCELLATION_EVENT,
  paymentProvider,
  type PaymentProviderAdapter,
  providerContext,
  type ReceivableSource,
  resolvePaymentGateway,
} from "../_shared/gestor/payment-gateway.ts";
import { serviceClient } from "../_shared/gestor/supabase.ts";

function retryAt(attempts: number): string {
  const seconds = Math.min(3600, 2 ** Math.min(attempts, 10) * 10);
  return new Date(Date.now() + seconds * 1000).toISOString();
}

function requiredEnv(name: string): string {
  const value = Deno.env.get(name);
  if (!value) throw new Error(`${name} is not configured.`);
  return value;
}

async function signedPost(input: {
  endpoint: string;
  secret: string;
  body: Record<string, unknown>;
  requestId: string;
  eventId: string;
}): Promise<Record<string, unknown>> {
  const bytes = new TextEncoder().encode(JSON.stringify(input.body));
  const response = await fetch(input.endpoint, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-yatta-signature": await hmacSha256(input.secret, bytes),
      "x-event-id": input.eventId,
      "x-request-id": input.requestId,
    },
    body: bytes,
    signal: AbortSignal.timeout(15_000),
  });

  if (!response.ok) {
    throw new Error(`Adapter returned HTTP ${response.status}.`);
  }
  return (await response.json()) as Record<string, unknown>;
}

async function deliverEva(event: Record<string, unknown>, requestIdValue: string): Promise<void> {
  const mode = Deno.env.get("GESTOR_EVA_MODE") ?? "fake";
  if (mode === "fake") return;

  await signedPost({
    endpoint: requiredEnv("GESTOR_EVA_EVENT_ENDPOINT"),
    secret: requiredEnv("GESTOR_EVA_WEBHOOK_SECRET"),
    body: (event.payload ?? {}) as Record<string, unknown>,
    requestId: requestIdValue,
    eventId: String(event.event_id),
  });
}

// Resultado de deliver(): "SIMULATED" quando nada saiu de propósito (modo fake).
type DeliveryOutcome = "SIMULATED" | void;

/**
 * Código de acesso da segunda via (public-payment-portal, action request) pelo
 * receptor da EVA, com category ACCESS_CODE: a EVA monta o texto e não guarda
 * o código. Fake: nada sai e o evento fica "simulado", nunca entregue.
 * Desligado, sem configuração, recusa 4xx ou código expirado: falha definitiva.
 * 5xx, 429 ou rede: nova tentativa com espera crescente, enquanto o código vale.
 */
async function deliverNotification(event: Record<string, unknown>): Promise<DeliveryOutcome> {
  const config = resolveEvaMessagesConfig((name) => Deno.env.get(name));
  if (config.mode === "fake") return "SIMULATED";
  if (config.mode === "off") {
    throw new EvaMessageError("Envio pela EVA desligado (GESTOR_EVA_MESSAGES_MODE=off).", false);
  }
  if (config.mode === "unconfigured") {
    throw new EvaMessageError(`Envio pela EVA não configurado: ${config.reason}`, false);
  }

  const organizationId = String(event.organization_id ?? "");
  const client = serviceClient();
  const { data: tenant, error: tenantError } = await client
    .from("platform_tenants")
    .select("slug")
    .eq("organization_id", organizationId)
    .maybeSingle();
  if (tenantError) throw tenantError;
  if (!tenant?.slug) throw new EvaMessageError("Empresa sem tenant cadastrado para a EVA.", false);

  const encryptionKey = requiredEnv("GESTOR_DATA_ENCRYPTION_KEY");
  const payload = (event.payload ?? {}) as Record<string, unknown>;
  const destination = await decryptJson(
    String(payload.deliveryDestinationCiphertext ?? ""),
    encryptionKey,
  );
  const otpPayload = await decryptJson(String(payload.otpCiphertext ?? ""), encryptionKey);

  const destinationValue = String(destination.value ?? "");
  const otp = String(otpPayload.otp ?? "");
  const channel = String(payload.channel ?? otpPayload.channel ?? "");
  const challengeId = String(payload.challengeId ?? event.aggregate_id ?? "");
  if (!destinationValue || !otp || !channel || !challengeId) {
    throw new EvaMessageError("Notification payload is incomplete.", false);
  }

  const message = buildAccessCodeMessage({
    tenantSlug: String(tenant.slug).toLowerCase(),
    organizationId,
    messageId: challengeId,
    // Um código novo sempre vem com um desafio novo, então a chave é nova.
    idempotencyKey: `access-code:${challengeId}`,
    channel,
    to: destinationValue,
    code: otp,
    expiresAt: String(payload.expiresAt ?? ""),
  });
  const outcome = await sendEvaMessage(config, message);
  if (outcome.kind === "SENT") return;
  const detail = `${outcome.message}${outcome.code ? ` (${outcome.code})` : ""}`;
  throw new EvaMessageError(detail, outcome.kind === "RETRY");
}

const SECOND_COPY_EVENT_TYPES = [
  "public_payment.second_copy.requested.v1",
  "billing.public_second_copy.requested.v2",
];

interface PreparedSecondCopy {
  client: ReturnType<typeof serviceClient>;
  copyRequestId: string;
  copyRequest: Record<string, unknown>;
  organizationId: string;
  calculation: Record<string, unknown>;
  asOfDate: string;
  idempotencyKey: string;
  receivableSource: ReceivableSource;
  receivableId: string;
}

// Carrega a solicitação de segunda via. Devolve null quando já foi emitida.
async function prepareSecondCopy(
  event: Record<string, unknown>,
): Promise<PreparedSecondCopy | null> {
  const client = serviceClient();
  const payload = (event.payload ?? {}) as Record<string, unknown>;
  const copyRequestId = String(payload.copyRequestId ?? "");
  if (!copyRequestId) throw new Error("Copy request ID is missing.");

  const { data: copyRequest, error: copyError } = await client
    .from("public_payment_copy_requests")
    .select(
      "id,organization_id,customer_account_id,counterparty_id,receivable_source,receivable_installment_id,receivable_obligation_id,requested_method,updated_amount_cents,calculation_snapshot,status,replacement_charge_id",
    )
    .eq("id", copyRequestId)
    .single();

  if (copyError || !copyRequest) {
    throw new Error("Public payment copy request not found.");
  }
  if (copyRequest.status === "ISSUED") return null;
  if (copyRequest.status === "CANCELLED" || copyRequest.status === "EXPIRED") {
    throw new Error("Copy request is not active.");
  }

  await client
    .from("public_payment_copy_requests")
    .update({ status: "PROCESSING", provider_error: null })
    .eq("id", copyRequestId);

  const calculation = (copyRequest.calculation_snapshot ?? {}) as Record<string, unknown>;
  const asOfDate =
    String(calculation.calculatedAt ?? "").slice(0, 10) || new Date().toISOString().slice(0, 10);

  const receivableSource: ReceivableSource =
    String(
      copyRequest.receivable_source ??
        (copyRequest.receivable_obligation_id ? "UNIVERSAL" : "LEGACY_ASSET"),
    ) === "UNIVERSAL"
      ? "UNIVERSAL"
      : "LEGACY_ASSET";
  const receivableId = String(
    receivableSource === "UNIVERSAL"
      ? (copyRequest.receivable_obligation_id ?? "")
      : (copyRequest.receivable_installment_id ?? ""),
  );
  if (!receivableId) throw new Error("Receivable reference is missing.");

  return {
    client,
    copyRequestId,
    copyRequest: copyRequest as Record<string, unknown>,
    organizationId: String(copyRequest.organization_id),
    calculation,
    asOfDate,
    idempotencyKey: `public-copy:${copyRequestId}`,
    receivableSource,
    receivableId,
  };
}

// Cria (ou reaproveita, pela idempotência do comando SQL) a cobrança local.
async function createLocalCharge(
  prepared: PreparedSecondCopy,
  dueDate: string,
): Promise<{ chargeId: string; amountCents: string }> {
  const { client, copyRequest, receivableSource, receivableId } = prepared;
  const chargeCommand =
    receivableSource === "UNIVERSAL"
      ? "command_create_universal_charge"
      : "command_create_asset_charge";
  const chargeInput =
    receivableSource === "UNIVERSAL"
      ? {
          organizationId: copyRequest.organization_id,
          receivableObligationId: receivableId,
          method: copyRequest.requested_method,
          asOfDate: prepared.asOfDate,
          chargeDueDate: dueDate,
          idempotencyKey: prepared.idempotencyKey,
        }
      : {
          organizationId: copyRequest.organization_id,
          installmentId: receivableId,
          method: copyRequest.requested_method,
          asOfDate: prepared.asOfDate,
          chargeDueDate: dueDate,
          idempotencyKey: prepared.idempotencyKey,
        };

  const { data: localCharge, error: commandError } = await client.rpc(chargeCommand, {
    input: chargeInput,
  });
  if (commandError || !localCharge) {
    throw new Error(commandError?.message ?? "Local charge command failed.");
  }

  const local = localCharge as Record<string, unknown>;
  const chargeId = String(local.chargeId ?? "");
  const amountCents = String(local.amountCents ?? "");
  if (!chargeId || !amountCents) {
    throw new Error("Local charge command returned an incomplete response.");
  }
  return { chargeId, amountCents };
}

// Marca a segunda via como emitida e registra a reemissão.
async function finalizeSecondCopy(
  prepared: PreparedSecondCopy,
  chargeId: string,
  amountCents: string,
): Promise<void> {
  const { client, copyRequest, copyRequestId, receivableSource, receivableId } = prepared;
  await client
    .from("public_payment_copy_requests")
    .update({
      status: "ISSUED",
      replacement_charge_id: chargeId,
      issued_at: new Date().toISOString(),
      expires_at: new Date(Date.now() + 24 * 60 * 60_000).toISOString(),
      provider_error: null,
    })
    .eq("id", copyRequestId);

  const { data: existingReissue } = await client
    .from("charge_reissues")
    .select("id")
    .eq("replacement_charge_id", chargeId)
    .maybeSingle();

  if (!existingReissue) {
    const { error: reissueError } = await client.from("charge_reissues").insert({
      organization_id: copyRequest.organization_id,
      source_charge_id: null,
      replacement_charge_id: chargeId,
      receivable_source: receivableSource,
      receivable_installment_id: receivableSource === "LEGACY_ASSET" ? receivableId : null,
      receivable_obligation_id: receivableSource === "UNIVERSAL" ? receivableId : null,
      reason: "SECOND_COPY",
      old_amount_cents: null,
      new_amount_cents: amountCents,
      calculation_snapshot: prepared.calculation,
    });
    if (reissueError) throw reissueError;
  }
}

// Segunda via no provedor de cobrança (destino = código do provedor): o portal
// enfileira aqui quando a emissão síncrona falha de forma transitória.
async function deliverProviderSecondCopy(
  provider: PaymentProviderAdapter,
  event: Record<string, unknown>,
): Promise<void> {
  const prepared = await prepareSecondCopy(event);
  if (!prepared) return;
  const { client, copyRequest, organizationId, receivableSource, receivableId } = prepared;

  const gateway = await resolvePaymentGateway(client, organizationId);
  if (gateway.gateway !== provider.code) {
    throw new Error(`Organization gateway is not ${provider.code}.`);
  }
  // Só a credencial do Vault da organização; sem ela, falha fechado.
  if (!gateway.ready) throw new Error(`${provider.displayName} credentials are not configured.`);

  const method = String(copyRequest.requested_method) === "BOLETO" ? "BOLETO" : "PIX";
  const amount = BigInt(String(copyRequest.updated_amount_cents ?? 0));
  const context = providerContext(gateway, client, requiredEnv("GESTOR_DATA_ENCRYPTION_KEY"));

  await provider.prepareIssue(context, {
    organizationId,
    receivableSource,
    receivableId,
    method,
    amountCents: amount,
  });
  const { chargeId, amountCents } = await createLocalCharge(
    prepared,
    new Date().toISOString().slice(0, 10),
  );
  if (amountCents !== amount.toString()) {
    throw new Error("Local charge diverged from the requested amount.");
  }

  await provider.issueCharge(context, {
    organizationId,
    receivableSource,
    receivableId,
    chargeId,
    method,
    amountCents: amount,
    idempotencyKey: prepared.idempotencyKey,
    lateFeeAlreadyApplied: BigInt(String(prepared.calculation.lateFeeCents ?? 0)) > 0n,
    counterpartyId: copyRequest.counterparty_id ? String(copyRequest.counterparty_id) : null,
  });

  await finalizeSecondCopy(prepared, chargeId, amountCents);
}

// Cancelamento no provedor da cobrança de uma parcela cancelada no Flow (caução
// da locação cancelada no acerto final; ver migration 202610170022). Paga ou em
// análise no gateway: erro de negócio, vai para dead letter para revisão manual.
async function deliverProviderChargeCancellation(
  provider: PaymentProviderAdapter,
  event: Record<string, unknown>,
): Promise<void> {
  const payload = (event.payload ?? {}) as Record<string, unknown>;
  const organizationId = String(event.organization_id ?? "");
  const chargeId = String(payload.chargeId ?? "");
  if (!organizationId || !chargeId) throw new Error("Invalid charge cancellation event.");

  const client = serviceClient();
  const gateway = await resolvePaymentGateway(client, organizationId);
  // Credencial só se a organização ainda usa este provedor; sem ela o adapter
  // cancela só o que nunca chegou ao gateway.
  const context = providerContext(gateway, client, requiredEnv("GESTOR_DATA_ENCRYPTION_KEY"));
  await provider.cancelCharge(
    { ...context, credentials: gateway.gateway === provider.code ? gateway.credentials : null },
    { organizationId, chargeId },
  );
}

async function deliverProvider(
  provider: PaymentProviderAdapter,
  event: Record<string, unknown>,
): Promise<void> {
  if (SECOND_COPY_EVENT_TYPES.includes(String(event.event_type))) {
    await deliverProviderSecondCopy(provider, event);
    return;
  }
  if (String(event.event_type) === CHARGE_CANCELLATION_EVENT) {
    await deliverProviderChargeCancellation(provider, event);
    return;
  }
  throw new Error(`Unsupported ${provider.code} event ${String(event.event_type)}.`);
}

// Provedor de cobrança com gateway externo para o destino do outbox; null se não for.
function externalProvider(destination: unknown): PaymentProviderAdapter | null {
  const provider = paymentProvider(destination);
  return provider?.external ? provider : null;
}

async function deliver(
  event: Record<string, unknown>,
  requestIdValue: string,
): Promise<DeliveryOutcome> {
  switch (String(event.destination)) {
    case "EVA":
      await deliverEva(event, requestIdValue);
      return;
    case "NOTIFICATIONS":
      return await deliverNotification(event);
    default: {
      const provider = externalProvider(event.destination);
      if (!provider) throw new Error(`Unsupported destination ${String(event.destination)}.`);
      await deliverProvider(provider, event);
    }
  }
}

gestorServe(async (request) => {
  const id = requestId(request);
  try {
    const internalSecret = Deno.env.get("GESTOR_INTERNAL_API_HMAC_SECRET");
    if (!internalSecret || request.headers.get("authorization") !== `Bearer ${internalSecret}`) {
      return jsonResponse({ error: "Unauthorized" }, 401);
    }

    const client = serviceClient();
    const workerName = `outbox-${crypto.randomUUID()}`;
    const claimed = await client.rpc("claim_outbox_events", {
      worker_name: workerName,
      batch_size: 20,
    });
    if (claimed.error) throw claimed.error;

    const results: Array<{ id: string; status: string }> = [];

    for (const event of (claimed.data ?? []) as Array<Record<string, unknown>>) {
      try {
        const outcome = await deliver(event, id);

        // Modo fake: nada saiu. O evento fecha como cancelado, com o motivo,
        // e nunca como entregue.
        const simulated = outcome === "SIMULATED";
        const delivered = await client
          .from("integration_outbox")
          .update({
            status: simulated ? "CANCELLED" : "DELIVERED",
            delivered_at: simulated ? null : new Date().toISOString(),
            locked_at: null,
            locked_by: null,
            last_error: simulated ? "SIMULATED: modo de teste, nada foi enviado." : null,
          })
          .eq("id", event.id);
        if (delivered.error) throw delivered.error;
        results.push({ id: String(event.id), status: simulated ? "SIMULATED" : "DELIVERED" });
      } catch (deliveryError) {
        const attempts = Number(event.attempts ?? 1);
        // Erro de negócio do provedor (ex.: parcela já paga) não melhora com retry.
        // Mensagem pela EVA: 4xx, envio desligado ou código expirado não melhoram com retry.
        const provider = externalProvider(event.destination);
        const dead =
          attempts >= 10 ||
          (provider !== null && !provider.isRetryableFailure(deliveryError)) ||
          (deliveryError instanceof EvaMessageError && !deliveryError.retryable);
        const message = deliveryError instanceof Error ? deliveryError.message : "Delivery failed.";

        if (provider !== null && SECOND_COPY_EVENT_TYPES.includes(String(event.event_type))) {
          const copyRequestId = String(
            ((event.payload ?? {}) as Record<string, unknown>).copyRequestId ?? "",
          );
          if (copyRequestId) {
            await client
              .from("public_payment_copy_requests")
              .update({
                status: dead ? "FAILED" : "PROCESSING",
                provider_error: message,
              })
              .eq("id", copyRequestId);
          }
        }

        const failed = await client
          .from("integration_outbox")
          .update({
            status: dead ? "DEAD_LETTER" : "RETRY",
            next_attempt_at: dead ? null : retryAt(attempts),
            locked_at: null,
            locked_by: null,
            last_error: message,
          })
          .eq("id", event.id);
        if (failed.error) throw failed.error;

        if (dead) {
          const moved = await client.from("dead_letter_events").insert({
            organization_id: event.organization_id,
            direction: "OUTBOX",
            source_table: "integration_outbox",
            source_id: event.id,
            provider_or_destination: event.destination,
            event_type: event.event_type,
            payload: event.payload,
            error_message: message,
            attempts,
          });
          if (moved.error) throw moved.error;
        }
        results.push({
          id: String(event.id),
          status: dead ? "DEAD_LETTER" : "RETRY",
        });
      }
    }

    return jsonResponse({
      workerName,
      delivered: results.length,
      results,
      requestId: id,
    });
  } catch (error) {
    return errorResponse(error, id);
  }
});
