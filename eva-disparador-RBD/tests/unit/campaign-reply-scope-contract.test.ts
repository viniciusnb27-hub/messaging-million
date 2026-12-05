import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("campaign reply scope contract", () => {
  it("maps proven campaign replies to the guarded agent-reply effect", async () => {
    const delivery = await readProjectFile("supabase/functions/_shared/messageDelivery.ts");

    expect(delivery).toContain('replyScope?: "spontaneous" | "campaign" | null');
    expect(delivery).toContain('context.replyScope === "campaign"');
    expect(delivery).toContain('"whatsapp_agent_reply"');
    expect(delivery).toContain('"campaign_reply"');
    expect(delivery).toContain('"spontaneous_inbound"');
    expect(delivery).toContain("reactive_reply_idempotency_missing");
    expect(delivery).toContain("eva_reserve_whatsapp_agent_reply_scope");
  });

  it("keeps the campaign exception tied to the same agent, device and sent contact", async () => {
    const campaignReply = await readProjectFile("supabase/functions/_shared/campaignReply.ts");

    expect(campaignReply).toContain("conversation.agent_id !== params.agentId");
    expect(campaignReply).toContain("conversation.device_id !== params.deviceId");
    expect(campaignReply).toContain('.eq("sent_device_id", params.deviceId)');
    expect(campaignReply).toContain('.eq("agent_id", params.agentId)');
    expect(campaignReply).toContain('.in("status", ["sent", "replied", "delivery_unknown"])');
  });

  it("claims only jobs with an active, route-specific reply scope", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260827205852_campaign_reply_scope.sql",
    );

    expect(migration).toContain("scope.active = true");
    expect(migration).toContain("scope.starts_at <= now()");
    expect(migration).toContain("scope.expires_at > now()");
    expect(migration).toContain("scope.used_attempts < scope.max_attempts");
    expect(migration).toContain("route_kind = 'spontaneous_inbound'");
    expect(migration).toContain("route_kind = 'campaign_reply'");
    expect(migration).toContain("binding.lifecycle = 'active'");
    expect(migration).toContain("agent.type = 'receptive'");
    expect(migration).toContain("agent.type = 'prospecting'");
  });

  it("does not allow the legacy route to fall back to draining bindings", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260827205852_campaign_reply_scope.sql",
    );
    const resolver = migration.slice(
      migration.indexOf("create or replace function public.resolve_inbound_route"),
    );

    expect(resolver).toContain("binding.lifecycle = 'active'");
    expect(resolver).not.toContain("binding.lifecycle in ('active', 'draining')");
    expect(resolver).not.toContain("binding.lifecycle IN ('active', 'draining')");
  });
});
