import { beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

const migrationPath = "supabase/migrations/20260906201427_eva_conversation_recoverable_reset.sql";

const mock = vi.hoisted(() => ({ log: vi.fn() }));
vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({ logEvent: mock.log }));
vi.mock("../../supabase/functions/_shared/campaignReply.ts", () => ({
  resolveCampaignReplyLink: vi.fn(async () => null),
}));

let dispatchInboundMessage: typeof import("../../supabase/functions/_shared/inbound.ts").dispatchInboundMessage;

beforeAll(
  async () =>
    ({ dispatchInboundMessage } = await import("../../supabase/functions/_shared/inbound.ts")),
);
beforeEach(() => vi.clearAllMocks());

describe("EVA recoverable conversation-history reset contract", () => {
  it("archives only closed/paused history, records a restore manifest, and preserves protected domains", async () => {
    const source = await readFile(resolve(process.cwd(), migrationPath), "utf8");

    expect(source).toContain("add column if not exists archived_at timestamptz");
    expect(source).toContain("status = 'closed' and agent_paused and not is_waiting_reply");
    expect(source).toContain("create table private.eva_conversation_reset_items");
    expect(source).toContain("previous_state jsonb not null");
    expect(source).toContain("message_count bigint not null");
    expect(source).toContain("'recoverable',true");
    expect(source).toContain("'leadsChanged',false");
    expect(source).toContain("'financeChanged',false");
    expect(source).toContain("'campaignsChanged',false");
    expect(source).toContain("'externalEffects',false");
    expect(source).toContain("'oldJobsRearmed',false");
  });

  it("blocks inflight delivery and running campaigns before archiving", async () => {
    const source = await readFile(resolve(process.cwd(), migrationPath), "utf8");

    expect(source).toContain("history_reset_inflight_delivery_requires_reconciliation");
    expect(source).toContain("status in ('pending','sending','delivery_unknown')");
    expect(source).toContain("state='processing'");
    expect(source).toContain("history_reset_campaigns_must_be_paused");
    expect(source).toContain("status='running'");
    expect(source).toContain("-- A history reset is never authorization to run a campaign.");
  });

  it("does not expose archived history to inbound writes", async () => {
    const source = await readFile(resolve(process.cwd(), migrationPath), "utf8");
    const inbound = await readFile(
      resolve(process.cwd(), "supabase/functions/_shared/inbound.ts"),
      "utf8",
    );

    expect(source).toContain("where contact_number is not null and archived_at is null");
    expect(source).toContain("c.device_id=p_device_id and c.archived_at is null");
    expect(source).toContain("conversation_history_archived");
    expect(inbound).toContain("if (conversation?.archived_at)");
    expect(inbound).toContain('reason: "conversation_history_archived"');

    const writes: string[] = [];
    const archivedConversation = {
      id: "archived",
      empresa_id: "empresa",
      agent_id: "agent",
      device_id: "device-a",
      instance_name: null,
      contact_number: "5511999990001",
      contact_name: null,
      status: "closed",
      agent_paused: true,
      is_waiting_reply: false,
      campaign_id: null,
      blast_contact_id: null,
      archived_at: "2026-09-06T20:14:27Z",
    };
    const query = (table: string) => {
      const filters: Array<[string, unknown]> = [];
      const result = () => {
        if (table === "conversations") return { data: archivedConversation, error: null };
        if (table === "agents")
          return {
            data: { id: "agent", user_id: "user", status: "active", type: "receptive" },
            error: null,
          };
        if (table === "blacklist") return { data: [], error: null };
        if (table === "messages")
          return {
            data: { id: "new-message", conversation_id: "archived" },
            error: null,
          };
        return { data: null, error: null };
      };
      const chain: any = {
        eq(key: string, value: unknown) {
          filters.push([key, value]);
          return chain;
        },
        select: () => chain,
        maybeSingle: async () => result(),
        then: (ok: any, fail: any) => Promise.resolve(result()).then(ok, fail),
        update: () => {
          writes.push(`update:${table}`);
          return chain;
        },
        insert: () => {
          writes.push(`insert:${table}`);
          return chain;
        },
      };
      return chain;
    };
    const db = {
      from: query,
      rpc: vi.fn(async (name: string) =>
        name === "resolve_inbound_route"
          ? {
              data: { conversation_id: "archived", agent_id: "agent", routing_conflict: false },
              error: null,
            }
          : { data: null, error: null },
      ),
    };

    const result = await dispatchInboundMessage({
      supabase: db,
      device: { id: "device-a" },
      instanceName: "instance",
      contactNumber: "5511999990001",
      contactName: "Contact",
      content: "new inbound after reset",
      externalMessageId: "new-message",
      logSource: "unit-test",
    });

    expect(result.body).toMatchObject({
      ok: true,
      skipped: true,
      reason: "conversation_history_archived",
    });
    expect(writes).toEqual([]);
    expect(db.rpc).not.toHaveBeenCalledWith("enqueue_agent_message_job", expect.anything());
  });

  it("creates an active conversation for a new inbound after the archived history is excluded", async () => {
    const writes: string[] = [];
    const activeConversation = {
      id: "new-conversation",
      empresa_id: "empresa",
      agent_id: "agent",
      device_id: "device-a",
      instance_name: "instance",
      contact_number: "5511999990001",
      contact_name: "Contact",
      status: "active",
      agent_paused: false,
      is_waiting_reply: false,
      campaign_id: null,
      blast_contact_id: null,
      archived_at: null,
    };
    const insertedMessage = { id: "new-message-row", conversation_id: activeConversation.id };
    const query = (table: string) => {
      const filters: Array<[string, unknown]> = [];
      const result = () => {
        if (table === "conversations") {
          const id = filters.find(([key]) => key === "id")?.[1];
          return {
            data:
              id === "archived"
                ? {
                    ...activeConversation,
                    id: "archived",
                    archived_at: "2026-09-06T20:14:27Z",
                    status: "closed",
                    agent_paused: true,
                  }
                : null,
            error: null,
          };
        }
        if (table === "agents")
          return {
            data: { id: "agent", user_id: "user", status: "active", type: "receptive" },
            error: null,
          };
        if (table === "blacklist") return { data: [], error: null };
        if (table === "messages") return { data: null, error: null };
        return { data: null, error: null };
      };
      const chain: any = {
        eq: (key: string, value: unknown) => {
          filters.push([key, value]);
          return chain;
        },
        is: () => chain,
        in: () => chain,
        order: () => chain,
        limit: () => chain,
        range: () => chain,
        select: () => chain,
        then: (ok: any, fail: any) => Promise.resolve(result()).then(ok, fail),
        maybeSingle: async () =>
          table === "agents"
            ? {
                data: { id: "agent", user_id: "user", status: "active", type: "receptive" },
                error: null,
              }
            : result(),
        update: () => {
          writes.push(`update:${table}`);
          return chain;
        },
        insert: () => {
          writes.push(`insert:${table}`);
          chain.maybeSingle = async () =>
            table === "conversations"
              ? { data: activeConversation, error: null }
              : table === "messages"
                ? { data: insertedMessage, error: null }
                : { data: null, error: null };
          return chain;
        },
      };
      return chain;
    };
    const db = {
      from: query,
      rpc: vi.fn(async (name: string) => {
        if (name === "resolve_inbound_route") {
          const call = db.rpc.mock.calls.filter(([rpcName]) => rpcName === name).length;
          return {
            data:
              call === 1
                ? {
                    conversation_id: "archived",
                    agent_id: "agent",
                    route_reason: "conversation",
                    routing_conflict: false,
                  }
                : {
                    conversation_id: null,
                    agent_id: "agent",
                    route_reason: "spontaneous_receptive_fallback",
                    routing_conflict: false,
                  },
            error: null,
          };
        }
        if (name === "enqueue_agent_message_job") return { data: "job-new", error: null };
        if (name === "eva_inbound_reply_queue_allowed") return { data: true, error: null };
        return { data: null, error: null };
      }),
    };

    const result = await dispatchInboundMessage({
      supabase: db,
      device: { id: "device-a" },
      instanceName: "instance",
      contactNumber: "5511999990001",
      contactName: "Contact",
      content: "new inbound after reset",
      externalMessageId: "external-new",
      logSource: "unit-test",
    });

    expect(result.body).toMatchObject({
      ok: true,
      queued: true,
      duplicate: false,
      job_id: "job-new",
    });
    expect(writes).toEqual(["insert:conversations", "insert:messages", "update:conversations"]);
    expect(db.rpc).toHaveBeenCalledWith(
      "enqueue_agent_message_job",
      expect.objectContaining({
        p_incoming_message_id: "new-message-row",
        p_conversation_id: "new-conversation",
        p_agent_id: "agent",
      }),
    );
  });

  it("returns a retryable 503 when one reroute still resolves to archived history", async () => {
    const writes: string[] = [];
    const archivedConversation = {
      id: "archived",
      empresa_id: "empresa",
      agent_id: "agent",
      device_id: "device-a",
      instance_name: null,
      contact_number: "5511999990001",
      contact_name: null,
      status: "closed",
      agent_paused: true,
      is_waiting_reply: false,
      campaign_id: null,
      blast_contact_id: null,
      archived_at: "2026-09-06T20:14:27Z",
    };
    const query = (table: string) => {
      const chain: any = {
        eq: () => chain,
        select: () => chain,
        maybeSingle: async () =>
          table === "conversations"
            ? { data: archivedConversation, error: null }
            : table === "agents"
              ? {
                  data: { id: "agent", user_id: "user", status: "active", type: "receptive" },
                  error: null,
                }
              : { data: null, error: null },
        then: (ok: any, fail: any) => Promise.resolve({ data: [], error: null }).then(ok, fail),
        update: () => {
          writes.push(`update:${table}`);
          return chain;
        },
        insert: () => {
          writes.push(`insert:${table}`);
          return chain;
        },
      };
      return chain;
    };
    const db = {
      from: query,
      rpc: vi.fn(async (name: string) =>
        name === "resolve_inbound_route"
          ? {
              data: { conversation_id: "archived", agent_id: "agent", routing_conflict: false },
              error: null,
            }
          : { data: null, error: null },
      ),
    };

    await expect(
      dispatchInboundMessage({
        supabase: db,
        device: { id: "device-a" },
        instanceName: "instance",
        contactNumber: "5511999990001",
        contactName: "Contact",
        content: "new inbound while reset is settling",
        externalMessageId: "external-new",
        logSource: "unit-test",
      }),
    ).rejects.toThrow("conversation_history_reset_in_progress");
    expect(writes).toEqual([]);
    // The warm-up decision (eva_warmup_inbound_decide) runs once, before
    // the first route lookup, and never on the retry.
    expect(db.rpc).toHaveBeenCalledTimes(3);
    expect(db.rpc).toHaveBeenNthCalledWith(1, "eva_warmup_inbound_decide", expect.anything());
    expect(db.rpc).toHaveBeenNthCalledWith(2, "resolve_inbound_route", expect.anything());
    expect(db.rpc).toHaveBeenNthCalledWith(3, "resolve_inbound_route", expect.anything());
  });
});
