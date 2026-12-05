import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("durable inbound processing contract", () => {
  it("routes inbound webhooks through the durable queue path", async () => {
    const evolution = await readProjectFile("supabase/functions/evolution-webhook/index.ts");
    const uazapi = await readProjectFile("supabase/functions/uazapi-webhook/index.ts");
    const sharedInbound = await readProjectFile("supabase/functions/_shared/inbound.ts");

    expect(evolution).toContain("dispatchInboundMessage");
    expect(evolution).toContain("transcribeInboundVoice");
    expect(evolution).toContain("voiceTranscriptInboxContent");
    expect(evolution).not.toContain("ai.gateway.lovable.dev");
    expect(evolution).not.toContain("getBase64FromMediaMessage");
    expect(uazapi).toContain("dispatchInboundMessage");
    expect(uazapi).toContain("function firstTextContent");
    expect(uazapi).toContain("firstTextContent(msg?.text, msg?.body, msg?.content, msg?.caption)");
    expect(evolution).not.toContain("/functions/v1/process-message");
    expect(uazapi).not.toContain("/functions/v1/process-message");
    expect(uazapi).toContain("messages_update");
    expect(uazapi).toContain("message_delivery_outbox");
    expect(sharedInbound).toContain('rpc("resolve_inbound_route"');
    expect(sharedInbound).toContain('rpc("enqueue_agent_message_job"');
    expect(sharedInbound).toContain('rpc("eva_crm_materialize_lead_for_new_message"');
    expect(sharedInbound).toContain('rpc("eva_mv_registrar_resposta"');
    const leadMaterialization = sharedInbound.indexOf(
      "await materializeCrmLeadForNewInboundMessage(input.supabase, stored.messageId, input);",
    );
    const replyAttribution = sharedInbound.indexOf(
      "await registerMessageVariationReply(input.supabase, stored.messageId, input);",
      leadMaterialization,
    );
    expect(leadMaterialization).toBeGreaterThanOrEqual(0);
    expect(replyAttribution).toBeGreaterThan(leadMaterialization);
    expect(sharedInbound).toContain('rpc("eva_inbound_reply_queue_allowed"');
    expect(sharedInbound).toContain("capture_only: true");
    expect(sharedInbound).toContain("Retry it even when a");
    expect(sharedInbound).toContain("crm_lead_materialization_failed");
    expect(sharedInbound).toContain('rpc("enqueue_inbound_routing_conflict"');
    expect(sharedInbound).toContain('.from("conversations")');
    expect(sharedInbound).toContain(".insert({");
    expect(sharedInbound).toContain('insertError?.code !== "23505"');
    expect(sharedInbound).not.toContain('onConflict: "agent_id,device_id,contact_number"');
    expect(sharedInbound).toContain('fetched?.status === "closed"');
    expect(sharedInbound).toContain('status: "active"');
    expect(sharedInbound).not.toContain('message: "Routing conflict"');
    expect(sharedInbound).not.toContain("find_blast_agent_for_reply");
  });

  it("claims queued jobs internally and invokes process-message from the worker", async () => {
    const worker = await readProjectFile("supabase/functions/process-message-worker/index.ts");

    expect(worker).toContain("requireInternalOrServiceRoleRequest");
    expect(worker).toContain("runtimeServiceCredentials");
    expect(worker).not.toContain("requireGatewayVerifiedServiceRoleToken");
    expect(worker).toContain('Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")');
    expect(worker).toContain("internalServiceRoleToken");
    expect(worker).toContain('rpc("claim_agent_message_jobs"');
    expect(worker).toContain("/functions/v1/process-message");
    expect(worker).toContain("computeAgentMessageRetryDelayMs");
    expect(worker).toContain('status: "succeeded"');
    expect(worker).toContain('status: "failed"');
  });

  it("quarantines unhealthy devices before automatic agent replies", async () => {
    const processor = await readProjectFile("supabase/functions/process-message/index.ts");

    expect(processor).toContain("getInstanceStatus(device)");
    expect(processor).toContain('rpc("record_device_health"');
    expect(processor).toContain("device_circuit_open");
    expect(processor).toContain("automaticSendBlocked");
  });

  it("keeps provider presence out of the durable inbound processor", async () => {
    const provider = await readProjectFile("supabase/functions/_shared/whatsappProvider.ts");
    const processor = await readProjectFile("supabase/functions/process-message/index.ts");

    expect(provider).toContain("/message/presence");
    expect(provider).toContain('presence: "composing"');
    expect(processor).not.toContain("sendPresence(");
    expect(processor).not.toContain("/message/presence");
  });

  it("recovers only a recent missing inbound webhook without duplicating messages", async () => {
    const checker = await readProjectFile("supabase/functions/check-webhook/index.ts");

    expect(checker).toContain("recoverLatestInboundFailure");
    expect(checker).toContain('entry.event !== "messages"');
    expect(checker).toContain("record.fromMe !== true");
    expect(checker).toContain("record.isGroup !== true");
    expect(checker).toContain('evolution_message_id", externalMessageId');
    expect(checker).toContain('status: "already_processed"');
  });
});
