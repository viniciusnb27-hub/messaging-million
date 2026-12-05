import { evaRpc } from "@/integrations/supabase/rpc";

export type CampaignReceiptContact = {
  contact_id: string;
  receipt_key: string | null;
  delivered_observed_at: string | null;
  read_observed_at: string | null;
};

export type CampaignReceiptAttempt = {
  attempt_id: string;
  contact_id: string;
  receipt_key: string | null;
  delivered_observed_at: string | null;
  read_observed_at: string | null;
};

export type CampaignReceiptReadModel = {
  contacts: CampaignReceiptContact[];
  attempts: CampaignReceiptAttempt[];
  unique_delivered_messages: number;
  unique_read_messages: number;
  observed_at: string;
};

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function isTimestamp(value: unknown): value is string | null {
  return value === null || (typeof value === "string" && Number.isFinite(Date.parse(value)));
}

function isReceiptKey(value: unknown): value is string | null {
  return value === null || (typeof value === "string" && /^[a-f0-9]{64}$/i.test(value));
}

function isReceiptContact(value: unknown): value is CampaignReceiptContact {
  return (
    isRecord(value) &&
    typeof value.contact_id === "string" &&
    isReceiptKey(value.receipt_key) &&
    isTimestamp(value.delivered_observed_at) &&
    isTimestamp(value.read_observed_at)
  );
}

function isReceiptAttempt(value: unknown): value is CampaignReceiptAttempt {
  return (
    isRecord(value) &&
    typeof value.attempt_id === "string" &&
    typeof value.contact_id === "string" &&
    isReceiptKey(value.receipt_key) &&
    isTimestamp(value.delivered_observed_at) &&
    isTimestamp(value.read_observed_at)
  );
}

function parseReadModel(value: unknown): CampaignReceiptReadModel {
  if (
    !isRecord(value) ||
    !Array.isArray(value.contacts) ||
    !value.contacts.every(isReceiptContact) ||
    !Array.isArray(value.attempts) ||
    !value.attempts.every(isReceiptAttempt) ||
    typeof value.unique_delivered_messages !== "number" ||
    !Number.isInteger(value.unique_delivered_messages) ||
    value.unique_delivered_messages < 0 ||
    typeof value.unique_read_messages !== "number" ||
    !Number.isInteger(value.unique_read_messages) ||
    value.unique_read_messages < 0 ||
    !isTimestamp(value.observed_at) ||
    value.observed_at === null
  ) {
    throw new Error("campaign_receipts_invalid_response");
  }
  return value as CampaignReceiptReadModel;
}

export async function readCampaignReceipts(campaignId: string, contactIds: string[]) {
  if (contactIds.length === 0) return null;
  if (contactIds.length > 1000) throw new Error("campaign_receipts_contact_limit");
  const { data, error } = await evaRpc("eva_blast_receipts_read", {
    p_campaign_id: campaignId,
    p_contact_ids: contactIds,
  });
  if (error) throw new Error(error.message || "campaign_receipts_unavailable");
  return parseReadModel(data);
}
