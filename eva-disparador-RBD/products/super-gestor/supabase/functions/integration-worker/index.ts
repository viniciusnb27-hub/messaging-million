import { encryptJson } from "../_shared/crypto.ts";
import { errorResponse, jsonResponse, requestId } from "../_shared/http.ts";
import { serviceClient } from "../_shared/supabase.ts";
import { processTelemedicineLifeJobs, type WorkerClient } from "./telemedicine-eva.ts";

function retryAt(attempts: number): string {
  const seconds = Math.min(3600, 2 ** Math.min(attempts, 10) * 10);
  return new Date(Date.now() + seconds * 1000).toISOString();
}

function text(value: unknown, name: string): string {
  if (typeof value !== "string" || value.length === 0) {
    throw new Error(`Missing ${name}.`);
  }
  return value;
}

function object(value: unknown): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    throw new Error("Invalid object payload.");
  }
  return value as Record<string, unknown>;
}

async function processEva(
  client: ReturnType<typeof serviceClient>,
  event: Record<string, unknown>,
): Promise<void> {
  const payload = object(event.payload);
  const organizationId = text(event.organization_id ?? payload.organizationId, "organizationId");
  const externalEventId = text(payload.externalEventId ?? event.event_id, "externalEventId");
  const externalLeadId = text(payload.externalLeadId, "externalLeadId");
  const externalSellerId = text(payload.externalSellerId, "externalSellerId");
  const customer = object(payload.customer);
  const phone = text(customer.phone, "customer.phone").replace(/\D/g, "");
  const key = Deno.env.get("DATA_ENCRYPTION_KEY");
  if (!key) throw new Error("DATA_ENCRYPTION_KEY is missing.");

  const seller = await client
    .from("sellers")
    .select("id")
    .eq("organization_id", organizationId)
    .eq("external_eva_seller_id", externalSellerId)
    .maybeSingle();
  if (seller.error) throw seller.error;

  const inserted = await client.from("sales_intents").upsert(
    {
      organization_id: organizationId,
      external_eva_event_id: externalEventId,
      external_eva_lead_id: externalLeadId,
      external_eva_campaign_id:
        typeof payload.externalCampaignId === "string" ? payload.externalCampaignId : null,
      seller_id: seller.data?.id ?? null,
      customer_name: text(customer.name, "customer.name"),
      customer_contact_masked: `***${phone.slice(-4)}`,
      encrypted_customer_contact: await encryptJson(
        {
          phone,
          email: typeof customer.email === "string" ? customer.email : null,
        },
        key,
      ),
      interested_products: Array.isArray(payload.interestedProducts)
        ? payload.interestedProducts
        : [],
      status: "RECEIVED",
      metadata: object(payload.metadata ?? {}),
    },
    { onConflict: "organization_id,external_eva_event_id", ignoreDuplicates: true },
  );
  if (inserted.error) throw inserted.error;
}

// Mesmo aviso à EVA que a baixa universal da Paglog faz para assinaturas.
async function notifyUniversalPaymentConfirmed(
  client: ReturnType<typeof serviceClient>,
  input: {
    organizationId: string;
    receivableObligationId: string;
    externalChargeId: string;
    amountCents: unknown;
  },
): Promise<void> {
  const obligationLookup = await client
    .from("receivable_obligations")
    .select("id,billing_agreement_id")
    .eq("id", input.receivableObligationId)
    .single();
  if (obligationLookup.error) throw obligationLookup.error;

  const agreementLookup = await client
    .from("billing_agreements")
    .select("id,source_kind,subscription_id,asset_agreement_id,order_id")
    .eq("id", obligationLookup.data.billing_agreement_id)
    .single();
  if (agreementLookup.error) throw agreementLookup.error;

  if (agreementLookup.data.subscription_id) {
    const subscriptionLookup = await client
      .from("subscriptions")
      .select("id,order_item_id")
      .eq("id", agreementLookup.data.subscription_id)
      .single();
    if (subscriptionLookup.error) throw subscriptionLookup.error;

    const orderItemLookup = await client
      .from("order_items")
      .select("order_id")
      .eq("id", subscriptionLookup.data.order_item_id)
      .single();
    if (orderItemLookup.error) throw orderItemLookup.error;

    const orderLookup = await client
      .from("orders")
      .select("id,correlation_id")
      .eq("id", orderItemLookup.data.order_id)
      .single();
    if (orderLookup.error) throw orderLookup.error;

    const outbox = await client.rpc("enqueue_outbox", {
      target_organization_id: input.organizationId,
      destination_name: "EVA",
      target_event_type: "billing.payment.confirmed.v1",
      target_aggregate_type: "order",
      target_aggregate_id: orderLookup.data.id,
      target_correlation_id: orderLookup.data.correlation_id,
      target_payload: {
        eventType: "billing.payment.confirmed.v1",
        orderId: orderLookup.data.id,
        receivableObligationId: input.receivableObligationId,
        externalChargeId: input.externalChargeId,
        amountCents: input.amountCents,
      },
    });
    if (outbox.error) throw outbox.error;
  }
}

async function processPaglog(
  client: ReturnType<typeof serviceClient>,
  event: Record<string, unknown>,
): Promise<void> {
  const payload = object(event.payload);
  const type = text(event.event_type ?? payload.type, "event type");
  if (!["PAYMENT_CONFIRMED", "PAYMENT_SETTLED"].includes(type)) return;

  const organizationId = text(event.organization_id ?? payload.organizationId, "organizationId");
  const externalChargeId = text(payload.chargeId ?? payload.externalChargeId, "chargeId");
  const eventId = text(event.event_id ?? payload.id, "eventId");
  const paidAt =
    typeof payload.occurredAt === "string" ? payload.occurredAt : new Date().toISOString();

  const chargeLookup = await client
    .from("charges")
    .select("id,invoice_id")
    .eq("organization_id", organizationId)
    .eq("provider", "PAGLOG")
    .eq("external_id", externalChargeId)
    .single();
  if (chargeLookup.error) throw chargeLookup.error;

  const universalItem = await client
    .from("invoice_items")
    .select("id,receivable_obligation_id")
    .eq("organization_id", organizationId)
    .eq("invoice_id", chargeLookup.data.invoice_id)
    .not("receivable_obligation_id", "is", null)
    .maybeSingle();
  if (universalItem.error) throw universalItem.error;

  if (universalItem.data?.receivable_obligation_id) {
    const universalResult = await client.rpc("command_record_universal_payment", {
      input: {
        organizationId,
        provider: "PAGLOG",
        providerEventId: eventId,
        externalChargeId,
        amountCents: text(payload.amountCents, "amountCents"),
        paidAt,
        rawPayload: payload,
      },
    });
    if (universalResult.error) throw universalResult.error;

    const universalCommand = object(universalResult.data);
    if (universalCommand.duplicate === true) return;

    await notifyUniversalPaymentConfirmed(client, {
      organizationId,
      receivableObligationId: universalItem.data.receivable_obligation_id,
      externalChargeId,
      amountCents: payload.amountCents,
    });
    return;
  }

  const assetInstallment = await client
    .from("receivable_installments")
    .select("id")
    .eq("organization_id", organizationId)
    .eq("invoice_id", chargeLookup.data.invoice_id)
    .maybeSingle();
  if (assetInstallment.error) throw assetInstallment.error;

  if (assetInstallment.data?.id) {
    const assetResult = await client.rpc("command_record_asset_payment", {
      input: {
        organizationId,
        provider: "PAGLOG",
        providerEventId: eventId,
        externalChargeId,
        amountCents: text(payload.amountCents, "amountCents"),
        paidAt,
        rawPayload: payload,
      },
    });
    if (assetResult.error) throw assetResult.error;
    return;
  }

  const result = await client.rpc("command_record_payment_confirmation", {
    input: {
      organizationId,
      provider: "PAGLOG",
      providerEventId: eventId,
      externalChargeId,
      amountCents: text(payload.amountCents, "amountCents"),
      paidAt,
      rawPayload: payload,
    },
  });
  if (result.error) throw result.error;

  const command = object(result.data);
  if (command.duplicate === true) return;
  const orderId = text(command.orderId, "orderId");
  const correlationId = text(command.correlationId, "correlationId");
  const outbox = await client.rpc("enqueue_outbox", {
    target_organization_id: organizationId,
    destination_name: "EVA",
    target_event_type: "billing.payment.confirmed.v1",
    target_aggregate_type: "order",
    target_aggregate_id: orderId,
    target_correlation_id: correlationId,
    target_payload: {
      eventType: "billing.payment.confirmed.v1",
      orderId,
      externalChargeId,
      amountCents: payload.amountCents,
    },
  });
  if (outbox.error) throw outbox.error;
}

// Asaas: o evento já foi validado e gravado em asaas_webhook_events pela
// Edge Function asaas-webhook. A baixa (pagamento, alocação, encargos,
// estorno, exclusão e atraso) é uma transação única no SQL, pelo mesmo
// caminho da Paglog (command_record_asset_payment / command_record_universal_payment).
async function processAsaas(
  client: ReturnType<typeof serviceClient>,
  event: Record<string, unknown>,
): Promise<void> {
  const payload = object(event.payload);
  const organizationId = text(event.organization_id ?? payload.organizationId, "organizationId");
  const eventId = text(event.event_id ?? payload.eventId, "eventId");

  const result = await client.rpc("command_process_asaas_webhook_event", {
    input: { organizationId, eventId },
  });
  if (result.error) throw result.error;

  const command = object(result.data);
  if (command.duplicate === true) return;
  if (command.path === "UNIVERSAL" && command.outcome === "payment_recorded") {
    await notifyUniversalPaymentConfirmed(client, {
      organizationId,
      receivableObligationId: text(command.receivableObligationId, "receivableObligationId"),
      externalChargeId: text(command.externalChargeId, "externalChargeId"),
      amountCents: command.amountCents,
    });
  }
}

async function processSignature(
  client: ReturnType<typeof serviceClient>,
  event: Record<string, unknown>,
): Promise<void> {
  const payload = object(event.payload);
  const type = text(event.event_type ?? payload.type, "event type");
  if (!["ENVELOPE_SIGNED", "contract.signed"].includes(type)) return;

  const organizationId = text(event.organization_id ?? payload.organizationId, "organizationId");
  const result = await client.rpc("command_mark_contract_signed", {
    input: {
      organizationId,
      externalEnvelopeId: text(payload.envelopeId ?? payload.externalEnvelopeId, "envelopeId"),
      signedAt:
        typeof payload.occurredAt === "string" ? payload.occurredAt : new Date().toISOString(),
      providerEventId: text(event.event_id ?? payload.id, "eventId"),
      payload,
    },
  });
  if (result.error) throw result.error;

  const command = object(result.data);
  if (command.duplicate === true) return;

  // Asset/receivable tenants do not use EVA as their operational authority.
  // Their agreement was activated transactionally by the signature command.
  if (command.vertical === "ASSET_RECEIVABLES") return;

  const outbox = await client.rpc("enqueue_outbox", {
    target_organization_id: organizationId,
    destination_name: "EVA",
    target_event_type: "contract.signed.v1",
    target_aggregate_type: "contract",
    target_aggregate_id: text(command.contractId, "contractId"),
    target_correlation_id: text(command.correlationId, "correlationId"),
    target_payload: {
      eventType: "contract.signed.v1",
      contractId: command.contractId,
      orderId: command.orderId,
    },
  });
  if (outbox.error) throw outbox.error;
}

async function processMobiMedical(
  client: ReturnType<typeof serviceClient>,
  event: Record<string, unknown>,
): Promise<void> {
  const payload = object(event.payload);
  const type = text(event.event_type ?? payload.type, "event type");
  const externalId = text(payload.beneficiaryId ?? payload.externalBeneficiaryId, "beneficiaryId");
  const statusByType: Record<string, string> = {
    BENEFICIARY_ACTIVE: "ACTIVE",
    BENEFICIARY_SUSPENDED: "SUSPENDED",
    BENEFICIARY_CANCELLED: "CANCELLED",
    PROVISIONING_FAILED: "ERROR",
  };
  const status = statusByType[type];
  if (!status) return;

  // L8: só a empresa do evento; sem empresa, o evento não altera nada.
  const organizationId = text(event.organization_id ?? payload.organizationId, "organizationId");
  const enrollment = await client
    .from("telemedicine_enrollments")
    .select("id, organization_id, subscription_member_id")
    .eq("organization_id", organizationId)
    .eq("external_id", externalId)
    .single();
  if (enrollment.error) throw enrollment.error;

  const update = await client
    .from("telemedicine_enrollments")
    .update({
      status,
      last_synced_at: new Date().toISOString(),
      provisioned_at: status === "ACTIVE" ? new Date().toISOString() : null,
      error_code:
        status === "ERROR" && typeof payload.errorCode === "string" ? payload.errorCode : null,
      error_message:
        status === "ERROR" && typeof payload.errorMessage === "string"
          ? payload.errorMessage
          : null,
      provider_payload: payload,
    })
    .eq("id", enrollment.data.id);
  if (update.error) throw update.error;

  const provisioningEvent = await client.from("telemedicine_provisioning_events").insert({
    organization_id: enrollment.data.organization_id,
    enrollment_id: enrollment.data.id,
    provider_event_id: text(event.event_id ?? payload.id, "eventId"),
    event_type: type,
    status,
    response_payload: payload,
    occurred_at:
      typeof payload.occurredAt === "string" ? payload.occurredAt : new Date().toISOString(),
  });
  if (provisioningEvent.error?.code !== "23505" && provisioningEvent.error) {
    throw provisioningEvent.error;
  }
}

async function processEvent(
  client: ReturnType<typeof serviceClient>,
  event: Record<string, unknown>,
): Promise<void> {
  switch (event.provider) {
    case "EVA":
      return processEva(client, event);
    case "PAGLOG":
      return processPaglog(client, event);
    case "ASAAS":
      return processAsaas(client, event);
    case "SIGNATURE":
      return processSignature(client, event);
    case "MOBIMEDICAL":
      return processMobiMedical(client, event);
    default:
      throw new Error(`Unsupported provider ${String(event.provider)}.`);
  }
}

Deno.serve(async (request) => {
  const id = requestId(request);

  try {
    const expected = Deno.env.get("INTERNAL_API_HMAC_SECRET");
    if (!expected || request.headers.get("authorization") !== `Bearer ${expected}`) {
      return jsonResponse({ error: "Unauthorized" }, 401);
    }

    const client = serviceClient();
    const workerName = `edge-worker-${crypto.randomUUID()}`;
    const claimed = await client.rpc("claim_inbox_events", {
      worker_name: workerName,
      batch_size: 20,
    });
    if (claimed.error) throw claimed.error;

    const results: Array<{ id: string; status: string }> = [];
    for (const rawEvent of claimed.data ?? []) {
      const event = rawEvent as Record<string, unknown>;
      const eventId = text(event.id, "inbox id");
      try {
        await processEvent(client, event);
        const completed = await client
          .from("integration_inbox")
          .update({
            status: "PROCESSED",
            processed_at: new Date().toISOString(),
            locked_at: null,
            locked_by: null,
            last_error: null,
          })
          .eq("id", eventId);
        if (completed.error) throw completed.error;
        results.push({ id: eventId, status: "PROCESSED" });
      } catch (processingError) {
        const attempts = Number(event.attempts ?? 1);
        const dead = attempts >= 10;
        const message =
          processingError instanceof Error ? processingError.message : "Processing failed.";
        const failed = await client
          .from("integration_inbox")
          .update({
            status: dead ? "DEAD_LETTER" : "RETRY",
            next_attempt_at: dead ? null : retryAt(attempts),
            locked_at: null,
            locked_by: null,
            last_error: message,
          })
          .eq("id", eventId);
        if (failed.error) throw failed.error;

        if (dead) {
          const moved = await client.from("dead_letter_events").insert({
            organization_id: event.organization_id ?? null,
            direction: "INBOX",
            source_table: "integration_inbox",
            source_id: eventId,
            provider_or_destination: String(event.provider ?? "UNKNOWN"),
            event_type: String(event.event_type ?? "UNKNOWN"),
            payload: object(event.payload),
            error_message: message,
            attempts,
          });
          if (moved.error) throw moved.error;
        }
        results.push({ id: eventId, status: dead ? "DEAD_LETTER" : "RETRY" });
      }
    }

    // Vidas da telemedicina pela EVA (L26). Desligado por padrão: nada sai.
    // Falha aqui não desfaz o que a caixa de entrada já processou.
    let telemedicine: unknown;
    try {
      telemedicine = await processTelemedicineLifeJobs(
        client as unknown as WorkerClient,
        (name) => Deno.env.get(name),
        { workerName },
      );
    } catch (telemedicineError) {
      telemedicine = {
        error:
          telemedicineError instanceof Error
            ? telemedicineError.message
            : "Falha na fila de vidas da telemedicina.",
      };
    }

    return jsonResponse({
      workerName,
      processed: results.length,
      results,
      telemedicine,
      requestId: id,
    });
  } catch (error) {
    return errorResponse(error, id);
  }
});
