/*
 * This adapter intentionally accepts an ungenerated Supabase client so the starter can
 * compile before `pnpm db:types`. Replace it with Database-generated typing after the
 * first local migration run.
 */
/* eslint-disable @typescript-eslint/no-unsafe-assignment */
import type { SupabaseClient } from "@supabase/supabase-js";
import type {
  CreateBillingCommand,
  CreateOrderCommand,
  CreatedBilling,
  CreatedOrder,
  PaymentConfirmationCommand,
  PaymentConfirmationResult,
  PlatformCommandStore,
  PlatformQueryStore,
  StoredSalesIntent,
} from "@yatta/application";
import {
  calculateSplit,
  createEvent,
  type CommissionEntry,
  type EventEnvelope,
  type PricingQuote,
  type SplitAllocation,
  type SplitRule,
  type UUID,
} from "@yatta/domain";

function jsonSafe(value: unknown): unknown {
  return JSON.parse(
    JSON.stringify(value, (_key, item: unknown) =>
      typeof item === "bigint" ? item.toString() : item,
    ),
  ) as unknown;
}

function requireData<T>(data: T | null, message: string): T {
  if (data === null) throw new Error(message);
  return data;
}

function reviveQuote(value: unknown): PricingQuote {
  const raw = value as {
    lines: Array<{
      componentId: string;
      componentCode: string;
      productCode: "FUNERAL" | "TELEMEDICINE";
      label: string;
      quantity: number;
      unitAmountCents: string;
      totalAmountCents: string;
      cadence: "ONE_TIME" | "INSTALLMENT" | "RECURRING" | "DISCOUNT";
      installments: number;
      metadata: Record<string, unknown>;
    }>;
    oneTimeTotalCents: string;
    installmentTotalCents: string;
    recurringTotalCents: string;
    discountTotalCents: string;
    grandFirstCycleCents: string;
    snapshot: PricingQuote["snapshot"];
  };

  return {
    lines: raw.lines.map((line) => ({
      ...line,
      unitAmountCents: BigInt(line.unitAmountCents),
      totalAmountCents: BigInt(line.totalAmountCents),
    })),
    oneTimeTotalCents: BigInt(raw.oneTimeTotalCents),
    installmentTotalCents: BigInt(raw.installmentTotalCents),
    recurringTotalCents: BigInt(raw.recurringTotalCents),
    discountTotalCents: BigInt(raw.discountTotalCents),
    grandFirstCycleCents: BigInt(raw.grandFirstCycleCents),
    snapshot: raw.snapshot,
  };
}

function productFirstCycle(quote: PricingQuote, productCode: "FUNERAL" | "TELEMEDICINE") {
  return quote.lines
    .filter((line) => line.productCode === productCode)
    .reduce((sum, line) => {
      if (line.cadence === "INSTALLMENT") {
        return sum + line.totalAmountCents / BigInt(Math.max(line.installments, 1));
      }
      return sum + line.totalAmountCents;
    }, 0n);
}

interface RpcOrderResult {
  id: UUID;
  number: string;
  contractIds: UUID[];
  subscriptionIds: UUID[];
  correlationId: UUID;
}

interface RpcBillingResult {
  invoiceId: UUID;
  chargeId: UUID;
  chargeAmountCents: string;
  idempotencyKey: string;
}

interface RpcPaymentResult {
  duplicate: boolean;
  chargeId?: UUID;
  orderId?: UUID;
  correlationId?: UUID;
  newlyActiveSubscriptions: Array<{
    id: UUID;
    productCode: "FUNERAL" | "TELEMEDICINE";
    status: string;
  }>;
  commissions: Array<{
    id: UUID;
    sellerId: UUID;
    orderItemId: UUID;
    paymentId: UUID;
    productCode: "FUNERAL" | "TELEMEDICINE";
    amountCents: string;
    status: CommissionEntry["status"];
    eligibleAt: string;
    ruleSnapshot: CommissionEntry["ruleSnapshot"];
  }>;
}

export class SupabasePlatformStore implements PlatformCommandStore, PlatformQueryStore {
  constructor(private readonly client: SupabaseClient) {}

  async receiveSalesIntent(input: {
    organizationId: UUID;
    externalEventId: string;
    externalLeadId: string;
    externalSellerId: string;
    externalCampaignId?: string;
    customerName: string;
    customerContactMasked: string;
    encryptedCustomerContact: string;
    interestedProducts: Array<"FUNERAL" | "TELEMEDICINE">;
    metadata: Record<string, unknown>;
  }): Promise<{ duplicate: boolean; intent: StoredSalesIntent }> {
    const sellerResult = await this.client
      .from("sellers")
      .select("id")
      .eq("organization_id", input.organizationId)
      .eq("external_eva_seller_id", input.externalSellerId)
      .maybeSingle();
    if (sellerResult.error) throw sellerResult.error;

    const payload = {
      organization_id: input.organizationId,
      external_eva_event_id: input.externalEventId,
      external_eva_lead_id: input.externalLeadId,
      external_eva_campaign_id: input.externalCampaignId ?? null,
      seller_id: sellerResult.data?.id ?? null,
      customer_name: input.customerName,
      customer_contact_masked: input.customerContactMasked,
      encrypted_customer_contact: input.encryptedCustomerContact,
      interested_products: input.interestedProducts,
      status: "RECEIVED",
      metadata: input.metadata,
    };

    const inserted = await this.client
      .from("sales_intents")
      .insert(payload)
      .select(
        "id, organization_id, external_eva_event_id, external_eva_lead_id, seller_id, interested_products, status",
      )
      .single();

    if (inserted.error?.code === "23505") {
      const existing = await this.client
        .from("sales_intents")
        .select(
          "id, organization_id, external_eva_event_id, external_eva_lead_id, seller_id, interested_products, status",
        )
        .eq("organization_id", input.organizationId)
        .eq("external_eva_event_id", input.externalEventId)
        .single();
      if (existing.error) throw existing.error;
      return { duplicate: true, intent: this.mapIntent(existing.data) };
    }
    if (inserted.error) throw inserted.error;
    return { duplicate: false, intent: this.mapIntent(inserted.data) };
  }

  async createOrder(input: CreateOrderCommand): Promise<CreatedOrder> {
    const rpcInput = {
      organizationId: input.organizationId,
      salesIntentId: input.salesIntentId ?? "",
      householdId: input.householdId,
      sellerId: input.sellerId ?? "",
      offerId: input.offerId,
      source: input.source,
      correlationId: input.correlationId,
      pricingSnapshot: jsonSafe(input.quote),
      totalFirstCycleCents: input.quote.grandFirstCycleCents.toString(),
      recurringTotalCents: input.quote.recurringTotalCents.toString(),
      items: input.items.map((item) => ({
        ...item,
        firstCycleCents: item.firstCycleCents.toString(),
        recurringCents: item.recurringCents.toString(),
        pricingSnapshot: jsonSafe(item.pricingSnapshot),
      })),
    };
    const result = await this.client.rpc("command_create_order", { input: rpcInput });
    if (result.error) throw result.error;
    const data = requireData(
      result.data as RpcOrderResult | null,
      "Order command returned no data.",
    );
    return data;
  }

  async createBilling(input: CreateBillingCommand): Promise<CreatedBilling> {
    const result = await this.client.rpc("command_create_billing", {
      input: {
        organizationId: input.organizationId,
        orderId: input.orderId,
        householdId: input.householdId,
        dueDate: input.dueDate,
        method: input.method,
        quote: jsonSafe(input.quote),
        allocations: input.allocations.map((allocation) => ({
          ...allocation,
          amountCents: allocation.amountCents.toString(),
        })),
        idempotencyKey: input.idempotencyKey,
      },
    });
    if (result.error) throw result.error;
    const data = requireData(
      result.data as RpcBillingResult | null,
      "Billing command returned no data.",
    );
    return {
      invoiceId: data.invoiceId,
      chargeId: data.chargeId,
      chargeAmountCents: BigInt(data.chargeAmountCents),
      idempotencyKey: data.idempotencyKey,
    };
  }

  async attachExternalCharge(input: {
    organizationId: UUID;
    chargeId: UUID;
    externalChargeId: string;
    externalCustomerId?: string;
    paymentUrlCiphertext?: string;
    pixCopyPasteCiphertext?: string;
    boletoBarcodeCiphertext?: string;
    providerPayload: Record<string, unknown>;
  }): Promise<void> {
    const update = await this.client
      .from("charges")
      .update({
        external_id: input.externalChargeId,
        external_customer_id: input.externalCustomerId ?? null,
        payment_url_ciphertext: input.paymentUrlCiphertext ?? null,
        pix_copy_paste_ciphertext: input.pixCopyPasteCiphertext ?? null,
        boleto_barcode_ciphertext: input.boletoBarcodeCiphertext ?? null,
        provider_payload: input.providerPayload,
        status: "PENDING",
      })
      .eq("organization_id", input.organizationId)
      .eq("id", input.chargeId);
    if (update.error) throw update.error;
  }

  async recordPaymentConfirmation(
    input: PaymentConfirmationCommand,
  ): Promise<PaymentConfirmationResult> {
    const result = await this.client.rpc("command_record_payment_confirmation", {
      input: {
        organizationId: input.organizationId,
        provider: input.provider,
        providerEventId: input.providerEventId,
        externalChargeId: input.externalChargeId,
        amountCents: input.amountCents.toString(),
        paidAt: input.paidAt,
        rawPayload: input.rawPayload,
      },
    });
    if (result.error) throw result.error;
    const data = requireData(
      result.data as RpcPaymentResult | null,
      "Payment command returned no data.",
    );
    if (data.duplicate) {
      return { duplicate: true, newlyActiveSubscriptionIds: [], commissions: [], events: [] };
    }

    const correlationId = data.correlationId ?? crypto.randomUUID();
    const events: EventEnvelope[] = [];
    if (data.orderId) {
      events.push(
        createEvent({
          eventId: crypto.randomUUID(),
          eventType: "billing.payment.confirmed.v1",
          organizationId: input.organizationId,
          aggregateType: "order",
          aggregateId: data.orderId,
          correlationId,
          source: "PAGLOG",
          payload: {
            externalChargeId: input.externalChargeId,
            amountCents: input.amountCents.toString(),
          },
        }),
      );
    }

    for (const subscription of data.newlyActiveSubscriptions) {
      events.push(
        createEvent({
          eventId: crypto.randomUUID(),
          eventType:
            subscription.productCode === "FUNERAL"
              ? "funeral.subscription.activated.v1"
              : "telemedicine.subscription.provisioning.v1",
          organizationId: input.organizationId,
          aggregateType: "subscription",
          aggregateId: subscription.id,
          correlationId,
          source: "PLATFORM",
          payload: {
            productCode: subscription.productCode,
            status: subscription.status,
          },
        }),
      );
    }

    const commissions: CommissionEntry[] = data.commissions.map((entry) => ({
      ...entry,
      amountCents: BigInt(entry.amountCents),
    }));
    for (const commission of commissions) {
      if (commission.status === "ELIGIBLE") {
        events.push(
          createEvent({
            eventId: crypto.randomUUID(),
            eventType: "commission.eligible.v1",
            organizationId: input.organizationId,
            aggregateType: "commission",
            aggregateId: commission.id,
            correlationId,
            source: "PLATFORM",
            payload: {
              sellerId: commission.sellerId,
              productCode: commission.productCode,
              amountCents: commission.amountCents.toString(),
            },
          }),
        );
      }
    }

    return {
      duplicate: false,
      ...(data.chargeId ? { chargeId: data.chargeId } : {}),
      ...(data.orderId ? { orderId: data.orderId } : {}),
      newlyActiveSubscriptionIds: data.newlyActiveSubscriptions.map((item) => item.id),
      commissions,
      events,
    };
  }

  async storeSignatureEnvelope(input: {
    organizationId: UUID;
    contractId: UUID;
    provider: string;
    externalId: string;
    idempotencyKey: string;
    status: string;
    signingUrlCiphertext?: string;
    providerPayload: Record<string, unknown>;
  }): Promise<UUID> {
    const result = await this.client
      .from("signature_envelopes")
      .upsert(
        {
          organization_id: input.organizationId,
          contract_id: input.contractId,
          provider: input.provider,
          external_id: input.externalId,
          idempotency_key: input.idempotencyKey,
          status: input.status,
          signing_url_ciphertext: input.signingUrlCiphertext ?? null,
          provider_payload: input.providerPayload,
          sent_at: new Date().toISOString(),
        },
        { onConflict: "organization_id,idempotency_key" },
      )
      .select("id")
      .single();
    if (result.error) throw result.error;
    return String(result.data.id);
  }

  async markContractSigned(input: {
    organizationId: UUID;
    externalEnvelopeId: string;
    signedAt: string;
    providerEventId: string;
    payload: Record<string, unknown>;
  }): Promise<{
    contractId: UUID;
    orderId?: UUID;
    agreementId?: UUID;
    correlationId: UUID;
    duplicate: boolean;
    vertical?: "PLANS_BENEFITS" | "ASSET_RECEIVABLES";
  }> {
    const result = await this.client.rpc("command_mark_contract_signed", {
      input: {
        organizationId: input.organizationId,
        externalEnvelopeId: input.externalEnvelopeId,
        signedAt: input.signedAt,
        providerEventId: input.providerEventId,
        payload: input.payload,
      },
    });
    if (result.error) throw result.error;
    return requireData(
      result.data as {
        contractId: UUID;
        orderId?: UUID;
        agreementId?: UUID;
        correlationId: UUID;
        duplicate: boolean;
        vertical?: "PLANS_BENEFITS" | "ASSET_RECEIVABLES";
      } | null,
      "Signature command returned no data.",
    );
  }

  async recordTelemedicineProvisioning(input: {
    organizationId: UUID;
    subscriptionMemberId: UUID;
    provider: string;
    externalId: string;
    idempotencyKey: string;
    status: string;
    firstAccessUrlCiphertext?: string;
    providerPayload: Record<string, unknown>;
  }): Promise<void> {
    const result = await this.client.from("telemedicine_enrollments").upsert(
      {
        organization_id: input.organizationId,
        subscription_member_id: input.subscriptionMemberId,
        provider: input.provider,
        external_id: input.externalId,
        idempotency_key: input.idempotencyKey,
        status: input.status,
        first_access_url_ciphertext: input.firstAccessUrlCiphertext ?? null,
        provisioned_at: input.status === "ACTIVE" ? new Date().toISOString() : null,
        last_synced_at: new Date().toISOString(),
        provider_payload: input.providerPayload,
      },
      { onConflict: "organization_id,idempotency_key" },
    );
    if (result.error) throw result.error;
  }

  async enqueueEvents(events: EventEnvelope[]): Promise<void> {
    if (events.length === 0) return;
    const result = await this.client.from("integration_outbox").insert(
      events.map((event) => ({
        organization_id: event.organizationId,
        destination: "EVA",
        event_id: event.eventId,
        event_type: event.eventType,
        aggregate_type: event.aggregateType,
        aggregate_id: event.aggregateId,
        correlation_id: event.correlationId,
        payload: jsonSafe(event),
        status: "PENDING",
      })),
    );
    if (result.error) throw result.error;
  }

  async getOrderContext(orderId: UUID): Promise<{
    organizationId: UUID;
    householdId: UUID;
    customerId: UUID;
    contractIds: UUID[];
    correlationId: UUID;
    quote: PricingQuote;
    splitAllocations: SplitAllocation[];
  }> {
    const orderResult = await this.client
      .from("orders")
      .select("id, organization_id, household_id, correlation_id, pricing_snapshot")
      .eq("id", orderId)
      .single();
    if (orderResult.error) throw orderResult.error;
    const order = orderResult.data as {
      organization_id: UUID;
      household_id: UUID;
      correlation_id: UUID;
      pricing_snapshot: unknown;
    };

    const householdResult = await this.client
      .from("households")
      .select("primary_person_id")
      .eq("id", order.household_id)
      .single();
    if (householdResult.error) throw householdResult.error;
    const customerId = String(householdResult.data.primary_person_id);

    const contractsResult = await this.client
      .from("contracts")
      .select("id")
      .eq("order_id", orderId);
    if (contractsResult.error) throw contractsResult.error;

    const quote = reviveQuote(order.pricing_snapshot);
    const allocations: SplitAllocation[] = [];
    for (const productCode of ["FUNERAL", "TELEMEDICINE"] as const) {
      const amount = productFirstCycle(quote, productCode);
      if (amount === 0n) continue;

      const ruleResult = await this.client
        .from("split_rules")
        .select("id, version")
        .eq("organization_id", order.organization_id)
        .eq("product_code", productCode)
        .eq("status", "ACTIVE")
        .lte("effective_from", new Date().toISOString().slice(0, 10))
        .order("version", { ascending: false })
        .limit(1)
        .single();
      if (ruleResult.error) throw ruleResult.error;

      const itemsResult = await this.client
        .from("split_rule_items")
        .select("recipient_code, mode, amount_cents, basis_points, priority, receives_remainder")
        .eq("split_rule_id", ruleResult.data.id)
        .order("priority");
      if (itemsResult.error) throw itemsResult.error;

      const rule: SplitRule = {
        id: String(ruleResult.data.id),
        version: Number(ruleResult.data.version),
        items: (
          itemsResult.data as Array<{
            recipient_code: string;
            mode: "FIXED" | "PERCENTAGE";
            amount_cents: number | string | null;
            basis_points: number | null;
            priority: number;
            receives_remainder: boolean;
          }>
        ).map((item) => ({
          recipientCode: item.recipient_code,
          productCode,
          mode: item.mode,
          ...(item.amount_cents !== null ? { amountCents: BigInt(item.amount_cents) } : {}),
          ...(item.basis_points !== null ? { basisPoints: item.basis_points } : {}),
          priority: item.priority,
          receivesRemainder: item.receives_remainder,
        })),
      };
      allocations.push(...calculateSplit(productCode, amount, rule));
    }

    return {
      organizationId: order.organization_id,
      householdId: order.household_id,
      customerId,
      contractIds: (contractsResult.data as Array<{ id: UUID }>).map((row) => row.id),
      correlationId: order.correlation_id,
      quote,
      splitAllocations: allocations,
    };
  }

  async listTelemedicineMembers(orderId: UUID): Promise<
    Array<{
      subscriptionId: UUID;
      subscriptionMemberId: UUID;
      personId: UUID;
      fullName: string;
      cpfToken?: string;
    }>
  > {
    const itemResult = await this.client
      .from("order_items")
      .select("id")
      .eq("order_id", orderId)
      .eq("product_code", "TELEMEDICINE");
    if (itemResult.error) throw itemResult.error;
    const itemIds = (itemResult.data as Array<{ id: UUID }>).map((row) => row.id);
    if (itemIds.length === 0) return [];

    const subscriptionsResult = await this.client
      .from("subscriptions")
      .select("id")
      .in("order_item_id", itemIds);
    if (subscriptionsResult.error) throw subscriptionsResult.error;
    const subscriptionIds = (subscriptionsResult.data as Array<{ id: UUID }>).map((row) => row.id);
    if (subscriptionIds.length === 0) return [];

    const membersResult = await this.client
      .from("subscription_members")
      .select("id, subscription_id, person_id")
      .in("subscription_id", subscriptionIds)
      .in("status", ["PENDING", "ACTIVE"]);
    if (membersResult.error) throw membersResult.error;
    const members = membersResult.data as Array<{
      id: UUID;
      subscription_id: UUID;
      person_id: UUID;
    }>;
    if (members.length === 0) return [];

    const peopleResult = await this.client
      .from("people")
      .select("id, full_name")
      .in(
        "id",
        members.map((member) => member.person_id),
      );
    if (peopleResult.error) throw peopleResult.error;
    const names = new Map(
      (peopleResult.data as Array<{ id: UUID; full_name: string }>).map((person) => [
        person.id,
        person.full_name,
      ]),
    );

    return members.map((member) => ({
      subscriptionId: member.subscription_id,
      subscriptionMemberId: member.id,
      personId: member.person_id,
      fullName: names.get(member.person_id) ?? "Beneficiário",
    }));
  }

  private mapIntent(row: {
    id: UUID;
    organization_id: UUID;
    external_eva_event_id: string;
    external_eva_lead_id: string;
    seller_id: UUID | null;
    interested_products: Array<"FUNERAL" | "TELEMEDICINE">;
    status: string;
  }): StoredSalesIntent {
    return {
      id: row.id,
      organizationId: row.organization_id,
      externalEventId: row.external_eva_event_id,
      externalLeadId: row.external_eva_lead_id,
      ...(row.seller_id ? { sellerId: row.seller_id } : {}),
      interestedProducts: row.interested_products,
      status: row.status,
    };
  }
}
