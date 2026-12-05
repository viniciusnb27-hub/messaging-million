import { receiptDecisionFromMessage, type OutboundReceiptDecision } from "./outbound-receipt.ts";

const MAX_RECEIPT_EVENTS = 128;

export class ReceiptBatchTooLargeError extends Error {
  constructor() {
    super(`receipt_batch_exceeds_limit:${MAX_RECEIPT_EVENTS}`);
  }
}

export type CampaignReceiptEvent = {
  providerMessageId: string;
  receipt: OutboundReceiptDecision;
};

type ReceiptRecord = {
  persisted: boolean;
  new_observation: boolean;
  matched_contacts: number;
  matched_attempts: number;
  matched_outbox: number;
  pending: boolean;
};

type ReceiptRpcClient = {
  rpc(
    name: "eva_whatsapp_receipt_record",
    params: { p_device_id: string; p_provider_message_id: string; p_status: string },
  ): PromiseLike<{ data: unknown; error: unknown }>;
};

export type CampaignReceiptSummary = {
  received: number;
  persisted: number;
  newObservations: number;
  duplicates: number;
  campaignContactObservationMatches: number;
  campaignAttemptObservationMatches: number;
  pending: number;
};

const emptySummary = (): CampaignReceiptSummary => ({
  received: 0,
  persisted: 0,
  newObservations: 0,
  duplicates: 0,
  campaignContactObservationMatches: 0,
  campaignAttemptObservationMatches: 0,
  pending: 0,
});

function asRecord(value: unknown): Record<string, unknown> {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
}

function validProviderMessageId(value: unknown): value is string {
  return (
    typeof value === "string" &&
    value.length >= 1 &&
    value.length <= 512 &&
    !/\s/u.test(value) &&
    !Array.from(value).some((character) => {
      const code = character.charCodeAt(0);
      return code <= 31 || code === 127;
    })
  );
}

function appendIndividualIds(value: unknown, ids: string[]) {
  if (validProviderMessageId(value)) ids.push(value);
  if (Array.isArray(value)) {
    for (const item of value) {
      if (validProviderMessageId(item)) ids.push(item);
    }
  }
}

function receiptDecision(record: Record<string, unknown>): OutboundReceiptDecision | null {
  return (
    receiptDecisionFromMessage(record) ||
    receiptDecisionFromMessage(asRecord(record.message)) ||
    receiptDecisionFromMessage(asRecord(record.data))
  );
}

function providerMessageIds(record: Record<string, unknown>): string[] {
  const ids: string[] = [];
  for (const source of [record, asRecord(record.message), asRecord(record.data)]) {
    appendIndividualIds(source.messageid, ids);
    appendIndividualIds(source.messageId, ids);
    appendIndividualIds(source.id, ids);
    appendIndividualIds(source.ids, ids);
    appendIndividualIds(source.messageIds, ids);
    appendIndividualIds(source.messageids, ids);
    appendIndividualIds(asRecord(source.key).id, ids);
  }
  return ids;
}

/**
 * UAZAPI receipt shapes vary by version. Only string ids are admitted; objects,
 * nested arrays, whitespace and control characters are never coerced into ids.
 */
export function extractUazapiReceiptEvents(messages: readonly unknown[]): CampaignReceiptEvent[] {
  const events: CampaignReceiptEvent[] = [];
  const seen = new Set<string>();
  for (const rawMessage of messages) {
    const message = asRecord(rawMessage);
    const receipt = receiptDecision(message);
    if (!receipt) continue;
    for (const providerMessageId of providerMessageIds(message)) {
      const key = `${receipt.status}\u0000${providerMessageId}`;
      if (seen.has(key)) continue;
      seen.add(key);
      if (events.length >= MAX_RECEIPT_EVENTS) throw new ReceiptBatchTooLargeError();
      events.push({ providerMessageId, receipt });
    }
  }
  return events;
}

function isNonNegativeSafeInteger(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0;
}

function parseReceiptRecord(value: unknown): ReceiptRecord | null {
  const record = asRecord(value);
  if (
    record.persisted !== true ||
    typeof record.new_observation !== "boolean" ||
    !isNonNegativeSafeInteger(record.matched_contacts) ||
    !isNonNegativeSafeInteger(record.matched_attempts) ||
    !isNonNegativeSafeInteger(record.matched_outbox) ||
    typeof record.pending !== "boolean"
  ) {
    return null;
  }
  return {
    persisted: true,
    new_observation: record.new_observation,
    matched_contacts: record.matched_contacts,
    matched_attempts: record.matched_attempts,
    matched_outbox: record.matched_outbox,
    pending: record.pending,
  };
}

/**
 * Records private receipt evidence before the legacy outbox projection is updated.
 * Match counters are observations, not distinct campaign contacts or attempts.
 */
export async function recordCampaignReceipts(
  service: ReceiptRpcClient,
  deviceId: string,
  events: readonly CampaignReceiptEvent[],
): Promise<CampaignReceiptSummary> {
  const summary = emptySummary();
  for (const event of events) {
    summary.received += 1;
    const { data, error } = await service.rpc("eva_whatsapp_receipt_record", {
      p_device_id: deviceId,
      p_provider_message_id: event.providerMessageId,
      p_status: event.receipt.status,
    });
    if (error) throw error;
    const record = parseReceiptRecord(data);
    if (!record) throw new Error("campaign_receipt_record_invalid_response");
    summary.persisted += 1;
    summary.newObservations += record.new_observation ? 1 : 0;
    summary.duplicates += record.new_observation ? 0 : 1;
    summary.campaignContactObservationMatches += record.matched_contacts;
    summary.campaignAttemptObservationMatches += record.matched_attempts;
    summary.pending += record.pending ? 1 : 0;
  }
  return summary;
}
