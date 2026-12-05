import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("reactive WhatsApp agent contract", () => {
  it("keeps campaigns separate from active receptive replies", async () => {
    const scheduler = await readProjectFile("scripts/eva-scheduler.mjs");
    const worker = await readProjectFile("supabase/functions/process-message-worker/index.ts");
    const delivery = await readProjectFile("supabase/functions/_shared/messageDelivery.ts");

    expect(scheduler).toContain('const agentRepliesEnabled = env.AGENT_REPLIES_ENABLED === "true"');
    expect(scheduler).toContain('jobs.push("voice-transcription-worker")');
    expect(scheduler).toContain(
      'if (config.agentRepliesEnabled) jobs.push("process-message-worker")',
    );
    expect(scheduler).toContain(
      '"x-eva-agent-replies-enabled": config.agentRepliesEnabled ? "true" : "false"',
    );
    expect(scheduler).toContain('job === "asaas-payment-inbox-worker"');
    expect(scheduler).toContain('"x-eva-internal-secret": config.asaasInboxWorkerSecret');
    expect(scheduler).toContain(
      'if (due("blast-processor", config.whatsappCampaignsEnabled, config.blastIntervalMs))',
    );
    expect(worker).toContain('Deno.env.get("AGENT_REPLIES_ENABLED") === "true"');
    expect(worker).not.toContain('Deno.env.get("OUTBOUND_MESSAGES_ENABLED") === "true"');
    expect(worker).toContain('agent.type !== "receptive" && !campaignReplyContext');
    expect(worker).toContain('agent.status !== "active"');
    expect(delivery).toContain(
      'context.agentType === "receptive" || context.replyScope === "campaign"',
    );
    expect(delivery).toContain("assertReactiveReplyDeliveryAllowed");
    expect(delivery).toContain("conversation.agent_paused === true");
    expect(delivery).toContain('"whatsapp_agent_reply"');
  });

  it("does not allow the reactive effect by default", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260811150140_enable_reactive_whatsapp_replies.sql",
    );

    expect(migration).toContain("'whatsapp_agent_reply'");
    expect(migration).toContain("'disabled'");
    expect(migration).toContain("private.eva_external_effect_empresa_allowlist");
    expect(migration).toContain("agent.type = 'receptive'");
    expect(migration).toContain("agent.status = 'active'");
    expect(migration).toContain(
      "status in ('pending', 'processing', 'succeeded', 'failed', 'cancelled')",
    );
    expect(migration).toContain("set_receptive_agent_reply_state");
    expect(migration).not.toContain("update private.eva_external_effect_controls");
  });

  it("gives receptive agents a clear pause and resume control", async () => {
    const page = await readProjectFile("src/components/agents/AgentDetail.tsx");

    expect(page).toContain('type === "receptive"');
    expect(page).toContain("Agente ligado");
    expect(page).toContain("Agente desligado");
    expect(page).toContain("Agentes de venda só trabalham dentro de campanhas aprovadas.");
    expect(page).toContain('supabase.rpc("set_receptive_agent_reply_state"');
  });
});
