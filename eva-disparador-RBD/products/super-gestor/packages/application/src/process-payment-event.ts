import type { EventEnvelope } from "@yatta/domain";
import type { PaymentProvider, VerifiedPaymentEvent, WebhookRequest } from "@yatta/integrations";
import type { PlatformCommandStore } from "./ports.js";

export class ProcessPaymentWebhookUseCase {
  constructor(
    private readonly provider: PaymentProvider,
    private readonly commands: PlatformCommandStore,
  ) {}

  async execute(
    organizationId: string,
    request: WebhookRequest,
  ): Promise<{ duplicate: boolean; events: EventEnvelope[] }> {
    const event: VerifiedPaymentEvent = await this.provider.verifyWebhook(request);

    if (event.eventType !== "PAYMENT_CONFIRMED" && event.eventType !== "PAYMENT_SETTLED") {
      return { duplicate: false, events: [] };
    }

    if (event.amountCents === undefined) {
      throw new Error("Payment event does not include amount.");
    }

    const result = await this.commands.recordPaymentConfirmation({
      organizationId,
      provider: this.provider.providerName,
      providerEventId: event.eventId,
      externalChargeId: event.externalChargeId,
      amountCents: event.amountCents,
      paidAt: event.occurredAt,
      rawPayload: event.payload,
    });

    if (!result.duplicate) {
      await this.commands.enqueueEvents(result.events);
    }

    return {
      duplicate: result.duplicate,
      events: result.events,
    };
  }
}
