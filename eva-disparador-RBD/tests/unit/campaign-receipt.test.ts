import { describe, expect, it } from "vitest";
import {
  extractUazapiReceiptEvents,
  ReceiptBatchTooLargeError,
  recordCampaignReceipts,
} from "../../supabase/functions/_shared/campaign-receipt";

function receiptResponse(overrides: Record<string, unknown> = {}) {
  return {
    persisted: true,
    new_observation: true,
    matched_contacts: 0,
    matched_attempts: 0,
    matched_outbox: 0,
    pending: true,
    ...overrides,
  };
}

function fakeReceiptService(
  response: { data: unknown; error: unknown },
  onCall?: (params: {
    p_device_id: string;
    p_provider_message_id: string;
    p_status: string;
  }) => void,
) {
  const calls: Array<{
    name: string;
    params: { p_device_id: string; p_provider_message_id: string; p_status: string };
  }> = [];
  return {
    calls,
    service: {
      rpc: async (
        name: "eva_whatsapp_receipt_record",
        params: { p_device_id: string; p_provider_message_id: string; p_status: string },
      ) => {
        calls.push({ name, params });
        onCall?.(params);
        return response;
      },
    },
  };
}

describe("campaign receipt ingestion", () => {
  it("preserves an early receipt as pending and sends the exact device parameters", async () => {
    const events = extractUazapiReceiptEvents([{ id: "provider-early", status: "delivered" }]);
    const { service, calls } = fakeReceiptService({ data: receiptResponse(), error: null });

    await expect(recordCampaignReceipts(service, "device-a", events)).resolves.toMatchObject({
      received: 1,
      persisted: 1,
      newObservations: 1,
      pending: 1,
    });
    expect(calls).toEqual([
      {
        name: "eva_whatsapp_receipt_record",
        params: {
          p_device_id: "device-a",
          p_provider_message_id: "provider-early",
          p_status: "delivered",
        },
      },
    ]);
  });

  it("counts duplicate observations without double-counting campaign matches", async () => {
    const events = extractUazapiReceiptEvents([
      { ids: ["provider-a", "provider-a"], status: "read" },
    ]);
    const { service } = fakeReceiptService({
      data: receiptResponse({ new_observation: false, matched_contacts: 1, matched_attempts: 1 }),
      error: null,
    });

    await expect(recordCampaignReceipts(service, "device-a", events)).resolves.toMatchObject({
      received: 1,
      duplicates: 1,
      campaignContactObservationMatches: 1,
      campaignAttemptObservationMatches: 1,
    });
  });

  it("keeps an existing outbox match distinct from a pending early receipt", async () => {
    const events = extractUazapiReceiptEvents([{ id: "provider-existing", status: "delivered" }]);
    const { service } = fakeReceiptService({
      data: receiptResponse({ matched_outbox: 1, pending: false }),
      error: null,
    });

    await expect(recordCampaignReceipts(service, "device-a", events)).resolves.toMatchObject({
      pending: 0,
    });
  });

  it("rejects object, whitespace and control-character ids while accepting independent array ids", () => {
    const events = extractUazapiReceiptEvents([
      {
        ids: [
          "provider-a",
          "provider-b",
          { id: "object" },
          ["nested"],
          "has space",
          "control\n",
          `nul${String.fromCharCode(0)}`,
          `unit-separator${String.fromCharCode(31)}`,
          `delete${String.fromCharCode(127)}`,
        ],
        status: "delivered",
      },
    ]);

    expect(events.map((event) => event.providerMessageId)).toEqual(["provider-a", "provider-b"]);
  });

  it("deduplicates only the same provider id and lifecycle status", () => {
    const events = extractUazapiReceiptEvents([
      { id: "provider-a", status: "delivered" },
      { id: "provider-a", status: "read" },
    ]);

    expect(
      events.map(({ providerMessageId, receipt }) => [providerMessageId, receipt.status]),
    ).toEqual([
      ["provider-a", "delivered"],
      ["provider-a", "read"],
    ]);
  });

  it("labels delivered and read matches for one provider id as observations, not distinct contacts", async () => {
    const events = extractUazapiReceiptEvents([
      { id: "provider-a", status: "delivered" },
      { id: "provider-a", status: "read" },
    ]);
    const { service } = fakeReceiptService({
      data: receiptResponse({ matched_contacts: 1, matched_attempts: 1, pending: false }),
      error: null,
    });

    await expect(recordCampaignReceipts(service, "device-a", events)).resolves.toMatchObject({
      received: 2,
      campaignContactObservationMatches: 2,
      campaignAttemptObservationMatches: 2,
    });
  });

  it("rejects 129 valid receipts before any persistence can begin", () => {
    const service = fakeReceiptService({ data: receiptResponse(), error: null });
    const oversized = [
      {
        ids: Array.from({ length: 129 }, (_, index) => `provider-${index}`),
        status: "delivered",
      },
    ];

    expect(() => extractUazapiReceiptEvents(oversized)).toThrow(ReceiptBatchTooLargeError);
    expect(service.calls).toEqual([]);
  });

  it("fails the webhook path when durable receipt persistence fails", async () => {
    const events = extractUazapiReceiptEvents([{ id: "provider-a", status: "delivered" }]);
    const failure = new Error("database unavailable");

    await expect(
      recordCampaignReceipts(
        fakeReceiptService({ data: null, error: failure }).service,
        "device-a",
        events,
      ),
    ).rejects.toThrow("database unavailable");
  });

  it.each([
    ["invalid new observation boolean", receiptResponse({ new_observation: "true" })],
    ["missing pending boolean", receiptResponse({ pending: undefined })],
    ["negative count", receiptResponse({ matched_contacts: -1 })],
    ["string count", receiptResponse({ matched_attempts: "1" })],
    ["missing outbox count", receiptResponse({ matched_outbox: undefined })],
  ])("fails closed for %s in the RPC response", async (_label, response) => {
    const events = extractUazapiReceiptEvents([{ id: "provider-a", status: "delivered" }]);

    await expect(
      recordCampaignReceipts(
        fakeReceiptService({ data: response, error: null }).service,
        "device-a",
        events,
      ),
    ).rejects.toThrow("campaign_receipt_record_invalid_response");
  });

  it("does not rewrite the authenticated device id supplied to the receipt RPC", async () => {
    const events = extractUazapiReceiptEvents([{ id: "provider-a", status: "delivered" }]);
    const { service, calls } = fakeReceiptService({ data: receiptResponse(), error: null });

    await recordCampaignReceipts(service, "device-authenticated", events);

    expect(calls).toEqual([
      {
        name: "eva_whatsapp_receipt_record",
        params: {
          p_device_id: "device-authenticated",
          p_provider_message_id: "provider-a",
          p_status: "delivered",
        },
      },
    ]);
  });
});
