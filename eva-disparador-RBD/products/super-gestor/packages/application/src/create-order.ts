import type { PricingQuote, UUID } from "@yatta/domain";
import { createEvent } from "@yatta/domain";
import type { PlatformCommandStore } from "./ports.js";

export interface CreateOrderInput {
  organizationId: UUID;
  salesIntentId?: UUID;
  householdId: UUID;
  sellerId?: UUID;
  offerId: UUID;
  source: "MANUAL" | "EVA" | "PUBLIC_ONBOARDING" | "IMPORT";
  quote: PricingQuote;
  items: Array<{
    productId: UUID;
    productVersionId: UUID;
    pricingRuleId: UUID;
    productCode: "FUNERAL" | "TELEMEDICINE";
    firstCycleCents: bigint;
    recurringCents: bigint;
    pricingSnapshot: Record<string, unknown>;
  }>;
}

export class CreateOrderUseCase {
  constructor(private readonly commands: PlatformCommandStore) {}

  async execute(input: CreateOrderInput) {
    const correlationId = crypto.randomUUID();
    const created = await this.commands.createOrder({
      ...input,
      correlationId,
    });

    const events = [
      createEvent({
        eventId: crypto.randomUUID(),
        eventType: "sales.order.created.v1",
        organizationId: input.organizationId,
        aggregateType: "order",
        aggregateId: created.id,
        correlationId,
        source: "PLATFORM",
        payload: {
          number: created.number,
          source: input.source,
          productCodes: input.items.map((item) => item.productCode),
        },
      }),
    ];

    await this.commands.enqueueEvents(events);
    return created;
  }
}
