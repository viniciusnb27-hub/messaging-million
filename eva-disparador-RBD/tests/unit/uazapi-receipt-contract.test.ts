import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("UAZAPI outbound receipt safety contract", () => {
  it("authenticates the provider device before parsing a receipt payload", async () => {
    const source = await readProjectFile("supabase/functions/uazapi-webhook/index.ts");

    const authentication = source.indexOf("requireProviderWebhookAuthentication");
    const parse = source.indexOf("JSON.parse(rawBody)");

    expect(authentication).toBeGreaterThan(-1);
    expect(parse).toBeGreaterThan(authentication);
    expect(source).toContain('new HttpError(400, "invalid_json"');
    expect(source).toContain('new HttpError(400, "invalid_payload"');
    expect(source).toContain("return errorResponse(req, error)");
  });

  it("binds each receipt to the authenticated device and exact provider message id", async () => {
    const source = await readProjectFile("supabase/functions/uazapi-webhook/index.ts");

    expect(source).toContain('.eq("device_id", authenticatedDeviceId)');
    expect(source).toContain('.eq("provider_message_id", providerMessageId)');
    expect(source).not.toContain("body.device_id");
    expect(source).not.toContain("msg.device_id");
  });

  it("persists private receipt evidence before applying the existing outbox projection", async () => {
    const source = await readProjectFile("supabase/functions/uazapi-webhook/index.ts");
    const helper = await readProjectFile("supabase/functions/_shared/campaign-receipt.ts");

    expect(source.indexOf("recordCampaignReceipts")).toBeLessThan(
      source.indexOf('.from("message_delivery_outbox")'),
    );
    expect(helper).toContain('rpc("eva_whatsapp_receipt_record"');
    expect(source).toContain('.select("id")');
    expect(source).toContain("receipts_persisted");
    expect(source).toContain("outbox_transitions");
    expect(source).toContain("campaign_contact_observation_matches");
    expect(source).toContain("campaign_attempt_observation_matches");
  });

  it("rejects an oversized receipt batch as HTTP 413 before durable persistence", async () => {
    const source = await readProjectFile("supabase/functions/uazapi-webhook/index.ts");

    expect(source).toContain("ReceiptBatchTooLargeError");
    expect(source).toContain("new HttpError(\n            413,");
    expect(source.indexOf("receipt_batch_too_large")).toBeLessThan(
      source.indexOf("recordCampaignReceipts(supabase"),
    );
  });

  it("keeps monotonic accepted-to-delivered-to-read lifecycle transitions in the helper", async () => {
    const webhook = await readProjectFile("supabase/functions/uazapi-webhook/index.ts");
    const helper = await readProjectFile("supabase/functions/_shared/outbound-receipt.ts");
    const campaignReceipt = await readProjectFile("supabase/functions/_shared/campaign-receipt.ts");

    expect(campaignReceipt).toContain('from "./outbound-receipt.ts"');
    expect(campaignReceipt).toContain("receiptDecisionFromMessage");
    expect(webhook).toContain("status: receipt.status");
    expect(webhook).toContain("[receipt.timestampColumn]");
    expect(webhook).toContain('.in("status", receipt.allowedCurrentStatuses)');
    expect(helper).toContain('status === "read"');
    expect(helper).toContain('allowedCurrentStatuses: ["accepted", "delivered"]');
    expect(helper).toContain('allowedCurrentStatuses: ["accepted"]');
  });

  it("does not mutate an outbox row for malformed or unrecognized receipt records", async () => {
    const webhook = await readProjectFile("supabase/functions/uazapi-webhook/index.ts");
    const helper = await readProjectFile("supabase/functions/_shared/outbound-receipt.ts");
    const campaignReceipt = await readProjectFile("supabase/functions/_shared/campaign-receipt.ts");

    expect(webhook).toContain("extractUazapiReceiptEvents(messages)");
    expect(campaignReceipt).toContain("validProviderMessageId");
    expect(campaignReceipt).toContain("if (!receipt) continue;");
    expect(helper).toContain("function outboundReceiptStatus");
    expect(helper).toContain('if (["read", "seen", "played", "4"].includes(status)) return "read"');
    expect(helper).toContain(
      'if (["delivered", "delivery", "3"].includes(status)) return "delivered"',
    );
  });
});
