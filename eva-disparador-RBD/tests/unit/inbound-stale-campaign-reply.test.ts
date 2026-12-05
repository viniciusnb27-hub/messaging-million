import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

const mock = vi.hoisted(() => ({
  log: vi.fn(),
  resolveCampaignReplyLink: vi.fn(async () => null),
}));
vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({ logEvent: mock.log }));
vi.mock("../../supabase/functions/_shared/campaignReply.ts", () => ({
  resolveCampaignReplyLink: mock.resolveCampaignReplyLink,
}));

let dispatchInboundMessage: typeof import("../../supabase/functions/_shared/inbound.ts").dispatchInboundMessage;

beforeAll(
  async () =>
    ({ dispatchInboundMessage } = await import("../../supabase/functions/_shared/inbound.ts")),
);
beforeEach(() => vi.clearAllMocks());

const MIGRATION = "supabase/migrations/20261024260000_eva_inbound_campaign_reply_eligibility.sql";

// The resolver already moved the conversation from the old campaign agent to the
// chip's receptive agent and cleared the campaign link (same conversation id).
const rehomedConversation = {
  id: "conv-owner",
  empresa_id: "empresa",
  agent_id: "spin",
  device_id: "chip01",
  instance_name: "chip01",
  contact_number: "5541999990001",
  contact_name: "Dono",
  status: "active",
  agent_paused: false,
  is_waiting_reply: false,
  campaign_id: null,
  blast_contact_id: null,
};

function fakeDb() {
  const writes: string[] = [];
  const from = (table: string) => {
    let inserting = false;
    const result = () => {
      if (table === "conversations") return { data: rehomedConversation, error: null };
      if (table === "agents")
        return {
          data: { id: "spin", user_id: "owner", status: "active", type: "receptive" },
          error: null,
        };
      if (table === "messages" && inserting)
        return { data: { id: "msg-oi", conversation_id: "conv-owner" }, error: null };
      if (table === "blacklist") return { data: [], error: null };
      return { data: null, error: null };
    };
    const query: any = {
      eq: () => query,
      is: () => query,
      in: () => query,
      order: () => query,
      limit: () => query,
      range: () => query,
      select: () => query,
      maybeSingle: async () => result(),
      then(resolve: any, reject: any) {
        return Promise.resolve(result()).then(resolve, reject);
      },
      update: () => {
        writes.push(`update:${table}`);
        return query;
      },
      insert: () => {
        writes.push(`insert:${table}`);
        inserting = true;
        return query;
      },
    };
    return query;
  };
  const rpc = vi.fn(async (name: string) => {
    if (name === "resolve_inbound_route")
      return {
        data: {
          conversation_id: "conv-owner",
          agent_id: "spin",
          route_reason: "stale_campaign_reply_rehomed",
          routing_conflict: false,
        },
        error: null,
      };
    if (name === "eva_inbound_reply_queue_allowed") return { data: true, error: null };
    if (name === "enqueue_agent_message_job") return { data: "job-spin", error: null };
    return { data: null, error: null };
  });
  return { writes, from, rpc };
}

describe("inbound from an old campaign contact", () => {
  it("queues the receptive agent on the same conversation, never the old campaign", async () => {
    const db = fakeDb();

    const result = await dispatchInboundMessage({
      supabase: db,
      device: { id: "chip01" },
      instanceName: "chip01",
      contactNumber: "5541999990001",
      contactName: "Dono",
      content: "Oi",
      externalMessageId: "wamid-oi",
      logSource: "uazapi",
    });

    expect(result.body).toMatchObject({ ok: true, queued: true, job_id: "job-spin" });
    expect(db.rpc).toHaveBeenCalledWith("enqueue_agent_message_job", {
      p_incoming_message_id: "msg-oi",
      p_conversation_id: "conv-owner",
      p_agent_id: "spin",
      p_device_id: "chip01",
    });
    // A receptive route never searches for a campaign link to re-attach.
    expect(mock.resolveCampaignReplyLink).not.toHaveBeenCalled();
    expect(db.writes).not.toContain("insert:conversations");
  });
});

describe("campaign reply eligibility contract", () => {
  it("gates the blast route on an active campaign, binding and reply scope", async () => {
    const sql = await readFile(resolve(process.cwd(), MIGRATION), "utf8");
    const helper = sql.slice(
      sql.indexOf("create or replace function private.eva_campaign_reply_route_eligible"),
      sql.indexOf("create or replace function private.eva_inbound_conversation_campaign_stale"),
    );

    expect(helper).toContain("binding.lifecycle = 'active'");
    expect(helper).toContain("scope.route_kind = 'campaign_reply'");
    expect(helper).toContain("scope.active");
    expect(helper).toContain("scope.expires_at > now()");
    expect(helper).toContain("scope.used_attempts < scope.max_attempts");
    expect(helper).toContain("not in ('draft', 'cancelled')");
    expect(helper).toContain("security invoker");

    const resolver = sql.slice(
      sql.indexOf("create or replace function public.resolve_inbound_route"),
    );
    expect(resolver).toContain(
      "private.eva_campaign_reply_route_eligible(p_device_id, campaign.agent_id, campaign.id, contact.id)",
    );
    expect(resolver).toContain("'stale_campaign_reply_rehomed'");
    expect(resolver).toContain("conversation.history.reset");
  });

  it("keeps every new routine closed to anon and authenticated", async () => {
    const sql = await readFile(resolve(process.cwd(), MIGRATION), "utf8");
    for (const fn of [
      "private.eva_campaign_reply_route_eligible(uuid, uuid, uuid, uuid)",
      "private.eva_inbound_conversation_campaign_stale(uuid, uuid, uuid)",
      "private.eva_inbound_rehome_stale_campaign_conversation(uuid, uuid)",
      "private.eva_reroute_stale_campaign_reply_job(uuid)",
      "public.resolve_inbound_route(uuid, text)",
    ]) {
      expect(sql).toMatch(
        new RegExp(
          `revoke all on function ${fn.replace(/[().]/g, "\\$&")}\\s+from public, anon, authenticated`,
        ),
      );
    }
  });
});
