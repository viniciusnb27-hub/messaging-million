import { createEvent, type UUID } from "@yatta/domain";
import type { PaymentProvider } from "@yatta/integrations";
import type { PlatformCommandStore, PlatformQueryStore } from "./ports.js";

export class CreateFirstChargeUseCase {
  constructor(
    private readonly commands: PlatformCommandStore,
    private readonly queries: PlatformQueryStore,
    private readonly payments: PaymentProvider,
    private readonly encryptSecret: (value: string) => Promise<string>,
  ) {}

  async execute(input: { orderId: UUID; method: "PIX" | "BOLETO"; dueDate: string }) {
    const context = await this.queries.getOrderContext(input.orderId);
    const idempotencyKey = `charge:first:${input.orderId}`;

    const billing = await this.commands.createBilling({
      organizationId: context.organizationId,
      orderId: input.orderId,
      householdId: context.householdId,
      dueDate: input.dueDate,
      method: input.method,
      quote: context.quote,
      allocations: context.splitAllocations,
      idempotencyKey,
    });

    const external = await this.payments.createCharge({
      idempotencyKey,
      customerId: context.customerId,
      amountCents: billing.chargeAmountCents,
      method: input.method,
      dueDate: input.dueDate,
      allocations: context.splitAllocations,
      metadata: {
        orderId: input.orderId,
        invoiceId: billing.invoiceId,
        chargeId: billing.chargeId,
        correlationId: context.correlationId,
      },
    });

    await this.commands.attachExternalCharge({
      organizationId: context.organizationId,
      chargeId: billing.chargeId,
      externalChargeId: external.externalId,
      ...(external.paymentUrl
        ? { paymentUrlCiphertext: await this.encryptSecret(external.paymentUrl) }
        : {}),
      ...(external.pixCopyPaste
        ? { pixCopyPasteCiphertext: await this.encryptSecret(external.pixCopyPaste) }
        : {}),
      ...(external.boletoBarcode
        ? { boletoBarcodeCiphertext: await this.encryptSecret(external.boletoBarcode) }
        : {}),
      providerPayload: external.raw,
    });

    await this.commands.enqueueEvents([
      createEvent({
        eventId: crypto.randomUUID(),
        eventType: "billing.charge.created.v1",
        organizationId: context.organizationId,
        aggregateType: "order",
        aggregateId: input.orderId,
        correlationId: context.correlationId,
        source: "PLATFORM",
        payload: {
          method: input.method,
          dueDate: input.dueDate,
          amountCents: billing.chargeAmountCents.toString(),
          externalChargeId: external.externalId,
        },
      }),
    ]);

    return {
      billing,
      external,
    };
  }
}
