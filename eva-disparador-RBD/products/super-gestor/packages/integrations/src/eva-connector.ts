import { createHmac, timingSafeEqual } from "node:crypto";
import { eventEnvelopeSchema, salesIntentSchema, type EventEnvelope } from "@yatta/domain";

export interface EvaConnector {
  publish(event: EventEnvelope): Promise<void>;
  verifySalesIntent(input: {
    rawBody: Uint8Array;
    signature: string;
  }): Promise<ReturnType<typeof salesIntentSchema.parse>>;
}

export class FakeEvaConnector implements EvaConnector {
  readonly published: EventEnvelope[] = [];

  async publish(event: EventEnvelope): Promise<void> {
    this.published.push(eventEnvelopeSchema.parse(event));
  }

  async verifySalesIntent(input: {
    rawBody: Uint8Array;
    signature: string;
  }): Promise<ReturnType<typeof salesIntentSchema.parse>> {
    if (input.signature !== "fake-eva-valid") throw new Error("Invalid fake EVA signature.");
    return salesIntentSchema.parse(JSON.parse(new TextDecoder().decode(input.rawBody)));
  }
}

export class HmacEvaConnector implements EvaConnector {
  constructor(
    private readonly inputSecret: string,
    private readonly outputEndpoint: string,
    private readonly outputSecret: string,
  ) {}

  async publish(event: EventEnvelope): Promise<void> {
    const body = JSON.stringify(eventEnvelopeSchema.parse(event));
    const signature = createHmac("sha256", this.outputSecret).update(body).digest("hex");

    const response = await fetch(this.outputEndpoint, {
      method: "POST",
      headers: {
        "content-type": "application/json",
        "x-eva-signature": signature,
        "x-event-id": event.eventId,
      },
      body,
    });

    if (!response.ok) {
      throw new Error(`EVA rejected event with HTTP ${response.status}.`);
    }
  }

  async verifySalesIntent(input: {
    rawBody: Uint8Array;
    signature: string;
  }): Promise<ReturnType<typeof salesIntentSchema.parse>> {
    const expected = createHmac("sha256", this.inputSecret).update(input.rawBody).digest("hex");

    const a = Buffer.from(input.signature);
    const b = Buffer.from(expected);
    if (a.length !== b.length || !timingSafeEqual(a, b)) {
      throw new Error("Invalid EVA HMAC.");
    }

    return salesIntentSchema.parse(JSON.parse(new TextDecoder().decode(input.rawBody)));
  }
}
