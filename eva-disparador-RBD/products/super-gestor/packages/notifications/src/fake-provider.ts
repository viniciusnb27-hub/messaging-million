import type {
  NotificationProvider,
  NotificationSendInput,
  NotificationSendResult,
} from "./types.js";

export class FakeNotificationProvider implements NotificationProvider {
  readonly providerName = "fake-notifications";
  readonly channels = ["WHATSAPP", "EMAIL", "SMS", "IN_APP"] as const;
  private readonly messages = new Map<string, NotificationSendResult>();
  private readonly idempotency = new Map<string, NotificationSendResult>();

  async send(input: NotificationSendInput): Promise<NotificationSendResult> {
    const existing = this.idempotency.get(input.idempotencyKey);
    if (existing) return existing;
    if (!this.channels.includes(input.recipient.channel)) throw new Error("Unsupported channel.");
    const result: NotificationSendResult = {
      externalId: `fake_notification_${crypto.randomUUID()}`,
      status: "DELIVERED",
      provider: this.providerName,
      raw: { fake: true, templateCode: input.templateCode, recipient: input.recipient.destination },
    };
    this.idempotency.set(input.idempotencyKey, result);
    this.messages.set(result.externalId, result);
    return result;
  }

  async getStatus(externalId: string): Promise<NotificationSendResult> {
    const result = this.messages.get(externalId);
    if (!result) throw new Error("Notification not found.");
    return result;
  }
}
