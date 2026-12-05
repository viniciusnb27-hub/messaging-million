import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("outbound delivery contract", () => {
  it("routes follow-up and reminder jobs through shared delivery tracking", async () => {
    const followup = await readProjectFile("supabase/functions/followup-engine/index.ts");
    const reminders = await readProjectFile(
      "supabase/functions/appointment-reminders-cron/index.ts",
    );

    for (const source of [followup, reminders]) {
      expect(source).toContain("requireInternalRequest(req)");
      expect(source).toContain('OUTBOUND_MESSAGES_ENABLED") !== "true"');
      expect(source).toContain('req.headers.get("x-eva-outbound-enabled") !== "true"');
      expect(source).toContain("getDeviceCredentials");
      expect(source).toContain("deliverTextMessage");
      expect(source).toContain("idempotencyKey:");
      expect(source).not.toContain('from("devices")\n        .select("*")');
      expect(source).not.toContain('from("messages").insert');
      expect(source).not.toContain("sendText(");
      expect(source).not.toContain("console.log(");
    }

    expect(followup).toContain('source: "followup"');
    expect(reminders).toContain('source: "appointment_reminder"');
  });

  it("keeps manually started campaigns separate from automatic outbound jobs", async () => {
    const scheduler = await readProjectFile("scripts/eva-scheduler.mjs");
    const processor = await readProjectFile("supabase/functions/blast-processor/index.ts");
    const start = await readProjectFile("supabase/functions/start-blast/index.ts");

    expect(scheduler).toContain(
      'const whatsappCampaignsEnabled = env.WHATSAPP_CAMPAIGNS_ENABLED === "true"',
    );
    expect(scheduler).toContain('job === "blast-processor" && config.whatsappCampaignsEnabled');
    expect(scheduler).toContain(
      'if (due("blast-processor", config.whatsappCampaignsEnabled, config.blastIntervalMs))',
    );
    expect(processor).toContain("requireInternalOrServiceRoleRequest(request)");
    expect(scheduler).toContain(
      'if (due("followup-cron", config.outboundEnabled, config.followupIntervalMs))',
    );
    expect(scheduler).toContain(
      'if (due("appointment-reminders-cron", config.outboundEnabled, config.reminderIntervalMs))',
    );
    expect(processor).toContain('request.headers.get("x-eva-outbound-enabled") !== "true"');
    expect(start).toContain('rpc("start_blast_campaign"');
    expect(start).not.toContain('Deno.env.get("OUTBOUND_MESSAGES_ENABLED")');
  });

  it("sends transfer summaries via outbox without storing them as assistant messages", async () => {
    const transfer = await readProjectFile("supabase/functions/transfer-on-pause/index.ts");

    expect(transfer).toContain("requireInternalRequest(req)");
    expect(transfer).toContain("getDeviceCredentials");
    expect(transfer).toContain("deliverTextMessage");
    expect(transfer).toContain('source: "transfer"');
    expect(transfer).toContain("idempotencyKey:");
    expect(transfer).toContain("persistMessage: false");
    expect(transfer).toContain("auditContent:");
    expect(transfer).not.toContain("sendText(");
    expect(transfer).not.toContain("console.log(");
    expect(transfer).not.toContain("devices(*)");
  });

  it("reads the transfer device from the conversation, since agents has no FK to devices", async () => {
    const transfer = await readProjectFile("supabase/functions/transfer-on-pause/index.ts");

    expect(transfer).toContain(
      "agents(*, agent_config(*)), devices(id, provider, instance_name, status)",
    );
    expect(transfer).toContain("if (conversationError) throw conversationError;");
    expect(transfer).not.toContain("agent?.devices");
  });

  it("does not retry uncertain or permanently rejected agent deliveries", async () => {
    const processMessage = await readProjectFile("supabase/functions/process-message/index.ts");

    expect(processMessage).toContain('error.category === "rate_limit"');
    expect(processMessage).toContain('error.outcome !== "unknown"');
    expect(processMessage).toContain("delivery_outcome: error.outcome");
    expect(processMessage).toContain("status: 200");
    expect(processMessage).toContain("status: 429");
    expect(processMessage).toContain("idempotencyKey: nextDeliveryKey");
    expect(processMessage).toContain("recoverAgentJobDeliveries");
    expect(processMessage).toContain('delivery_outcome: "previous_attempt_recovered"');
    expect(processMessage).toContain(
      'throw automaticSendFailure ?? new Error("Automatic provider sends are quarantined")',
    );
  });
});
