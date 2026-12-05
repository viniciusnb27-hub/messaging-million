export const NOTIFICATION_CHANNELS = ["WHATSAPP", "EMAIL", "SMS", "IN_APP"] as const;
export type NotificationChannel = (typeof NOTIFICATION_CHANNELS)[number];

export interface NotificationRecipient {
  referenceId: string;
  displayName?: string;
  destination: string;
  channel: NotificationChannel;
  locale?: string;
}

export interface NotificationMessage {
  subject?: string;
  text: string;
  html?: string;
}

export interface NotificationSendInput {
  idempotencyKey: string;
  tenantId: string;
  templateCode: string;
  recipient: NotificationRecipient;
  message: NotificationMessage;
  metadata: Record<string, string>;
}

export interface NotificationSendResult {
  externalId: string;
  status: "QUEUED" | "SENT" | "DELIVERED" | "FAILED";
  provider: string;
  raw: Record<string, unknown>;
}

export interface NotificationProvider {
  readonly providerName: string;
  readonly channels: readonly NotificationChannel[];
  send(input: NotificationSendInput): Promise<NotificationSendResult>;
  getStatus(externalId: string): Promise<NotificationSendResult>;
}
