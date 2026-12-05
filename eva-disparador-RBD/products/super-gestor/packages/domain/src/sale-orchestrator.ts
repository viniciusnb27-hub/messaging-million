import type { EventEnvelope } from "./events.js";
import { createEvent } from "./events.js";
import type { PricingQuote } from "./pricing.js";
import type { SplitAllocation } from "./split.js";
import type { UUID } from "./types.js";

export interface OrchestratorPaymentProvider {
  createCharge(input: {
    idempotencyKey: string;
    customerId: UUID;
    amountCents: bigint;
    method: "PIX" | "BOLETO";
    dueDate: string;
    allocations: SplitAllocation[];
    metadata: Record<string, string>;
  }): Promise<{ externalId: string; status: string; paymentUrl: string }>;
}

export interface OrchestratorSignatureProvider {
  createEnvelope(input: {
    idempotencyKey: string;
    contractId: UUID;
    documentName: string;
    signers: Array<{
      name: string;
      email?: string;
      phone?: string;
      role: "CONTRACTING_PARTY";
      authentication: "EMAIL" | "SMS_OTP" | "WHATSAPP_OTP" | "ADVANCED";
    }>;
  }): Promise<{ externalId: string; status: string; signingUrl: string }>;
}

export interface OrchestratorTelemedicineProvider {
  provisionBeneficiary(input: {
    idempotencyKey: string;
    subscriptionId: UUID;
    personId: UUID;
    fullName: string;
    cpfToken?: string;
  }): Promise<{ externalId: string; status: string }>;
}

export interface OrchestratorEvaConnector {
  publish(event: EventEnvelope): Promise<void>;
}

export interface PreparedSale {
  organizationId: UUID;
  orderId: UUID;
  contractId: UUID;
  customerId: UUID;
  correlationId: UUID;
  quote: PricingQuote;
  splitAllocations: SplitAllocation[];
}

export class SaleOrchestrator {
  constructor(
    private readonly payment: OrchestratorPaymentProvider,
    private readonly signature: OrchestratorSignatureProvider,
    private readonly telemedicine: OrchestratorTelemedicineProvider,
    private readonly eva: OrchestratorEvaConnector,
  ) {}

  async startSignature(
    sale: PreparedSale,
    signer: { name: string; email?: string; phone?: string },
  ) {
    const envelope = await this.signature.createEnvelope({
      idempotencyKey: `signature:${sale.contractId}`,
      contractId: sale.contractId,
      documentName: `Contrato ${sale.contractId}`,
      signers: [
        {
          name: signer.name,
          ...(signer.email ? { email: signer.email } : {}),
          ...(signer.phone ? { phone: signer.phone } : {}),
          role: "CONTRACTING_PARTY",
          authentication: "EMAIL",
        },
      ],
    });

    await this.eva.publish(
      createEvent({
        eventId: crypto.randomUUID(),
        eventType: "contract.signature.requested.v1",
        organizationId: sale.organizationId,
        aggregateType: "contract",
        aggregateId: sale.contractId,
        correlationId: sale.correlationId,
        source: "PLATFORM",
        payload: { envelopeExternalId: envelope.externalId, status: envelope.status },
      }),
    );

    return envelope;
  }

  async createFirstCharge(sale: PreparedSale, method: "PIX" | "BOLETO", dueDate: string) {
    const charge = await this.payment.createCharge({
      idempotencyKey: `charge:first:${sale.orderId}`,
      customerId: sale.customerId,
      amountCents: sale.quote.grandFirstCycleCents,
      method,
      dueDate,
      allocations: sale.splitAllocations,
      metadata: {
        orderId: sale.orderId,
        contractId: sale.contractId,
        correlationId: sale.correlationId,
      },
    });

    await this.eva.publish(
      createEvent({
        eventId: crypto.randomUUID(),
        eventType: "billing.charge.created.v1",
        organizationId: sale.organizationId,
        aggregateType: "order",
        aggregateId: sale.orderId,
        correlationId: sale.correlationId,
        source: "PLATFORM",
        payload: { chargeExternalId: charge.externalId, status: charge.status },
      }),
    );

    return charge;
  }

  async provisionTelemedicine(input: {
    sale: PreparedSale;
    subscriptionId: UUID;
    personId: UUID;
    fullName: string;
    cpfToken?: string;
  }) {
    const result = await this.telemedicine.provisionBeneficiary({
      idempotencyKey: `telemedicine:${input.subscriptionId}:${input.personId}`,
      subscriptionId: input.subscriptionId,
      personId: input.personId,
      fullName: input.fullName,
      ...(input.cpfToken ? { cpfToken: input.cpfToken } : {}),
    });

    await this.eva.publish(
      createEvent({
        eventId: crypto.randomUUID(),
        eventType: "telemedicine.beneficiary.provisioned.v1",
        organizationId: input.sale.organizationId,
        aggregateType: "subscription",
        aggregateId: input.subscriptionId,
        correlationId: input.sale.correlationId,
        source: "PLATFORM",
        payload: {
          personId: input.personId,
          externalId: result.externalId,
          status: result.status,
        },
      }),
    );

    return result;
  }
}
