import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("campaign reply routing contract", () => {
  it("allows outbound replies only with a same-agent, same-device sent campaign context", async () => {
    const shared = await readProjectFile("supabase/functions/_shared/campaignReply.ts");
    const worker = await readProjectFile("supabase/functions/process-message-worker/index.ts");
    const processMessage = await readProjectFile("supabase/functions/process-message/index.ts");

    expect(shared).toContain("conversationId: string");
    expect(shared).toContain("conversation.agent_id !== params.agentId");
    expect(shared).toContain("conversation.device_id !== params.deviceId");
    expect(shared).toContain('.eq("sent_device_id", params.deviceId)');
    expect(shared).toContain('.in("status", ["sent", "replied", "delivery_unknown"])');
    expect(shared).toContain('.eq("agent_id", params.agentId)');
    expect(worker).toContain("hasCampaignReplyContext");
    expect(worker).toContain('agent.type !== "receptive" && !campaignReplyContext');
    expect(processMessage).toContain("hasCampaignReplyContext");
    expect(processMessage).toContain('agent.type !== "receptive" && !campaignReplyContext');
  });

  it("keeps unproven outbound and non-active conversations fail-closed", async () => {
    const worker = await readProjectFile("supabase/functions/process-message-worker/index.ts");
    const processMessage = await readProjectFile("supabase/functions/process-message/index.ts");

    expect(worker).toContain("conversation.agent_paused === true");
    expect(worker).toContain('conversation.status !== "active"');
    expect(processMessage).toContain("conversationResult.data.agent_paused === true");
    expect(processMessage).toContain('conversationResult.data.status !== "active"');
  });
});
