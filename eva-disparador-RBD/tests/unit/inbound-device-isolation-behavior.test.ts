import { beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

const mock = vi.hoisted(() => ({ log: vi.fn() }));
vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({ logEvent: mock.log }));
vi.mock("../../supabase/functions/_shared/campaignReply.ts", () => ({
  resolveCampaignReplyLink: vi.fn(async () => null),
}));

let dispatchInboundMessage: typeof import("../../supabase/functions/_shared/inbound.ts").dispatchInboundMessage;
const device = "device-a";
const routeConversation = {
  id: "route",
  agent_id: "agent",
  device_id: device,
  instance_name: null,
  contact_number: "5511999990001",
  contact_name: null,
  status: "active",
  agent_paused: false,
  is_waiting_reply: false,
  campaign_id: null,
  blast_contact_id: null,
};
const foreignConversation = {
  ...routeConversation,
  id: "foreign",
  contact_number: "5511999990002",
};

beforeAll(
  async () =>
    ({ dispatchInboundMessage } = await import("../../supabase/functions/_shared/inbound.ts")),
);
beforeEach(() => vi.clearAllMocks());

function fakeDb({
  existing = null as null | { id: string; conversation_id: string },
  duplicate = false,
} = {}) {
  const writes: string[] = [];
  const from = (table: string) => {
    const filters: Array<[string, unknown]> = [];
    const result = () => {
      if (
        table === "messages" &&
        filters.some(([k, v]) => k === "evolution_message_id" && v === "external")
      )
        return { data: existing, error: null };
      if (table === "conversations") {
        const id = filters.find(([k]) => k === "id")?.[1];
        return { data: id === "foreign" ? foreignConversation : routeConversation, error: null };
      }
      if (table === "agents")
        return {
          data: { id: "agent", user_id: "user", status: "active", type: "receptive" },
          error: null,
        };
      if (table === "blacklist") return { data: [], error: null };
      return { data: null, error: null };
    };
    const query: any = {
      eq(k: string, v: unknown) {
        filters.push([k, v]);
        return query;
      },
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
        return duplicate
          ? {
              select: () => ({
                maybeSingle: async () => ({ data: null, error: { code: "23505" } }),
              }),
            }
          : query;
      },
    };
    return query;
  };
  return {
    writes,
    from,
    rpc: vi.fn(async (name: string) =>
      name === "resolve_inbound_route"
        ? {
            data: { conversation_id: "route", agent_id: "agent", routing_conflict: false },
            error: null,
          }
        : name === "enqueue_agent_message_job"
          ? { data: "job", error: null }
          : { data: null, error: null },
    ),
  };
}

describe("dispatchInboundMessage device collision behavior", () => {
  it("rejects a foreign existing id before name/waiting writes or queueing", async () => {
    const db = fakeDb({ existing: { id: "message", conversation_id: "foreign" } });
    const result = await dispatchInboundMessage({
      supabase: db,
      device: { id: device },
      instanceName: "a",
      contactNumber: "5511999990001",
      contactName: "Name",
      content: "x",
      externalMessageId: "external",
      logSource: "test",
    });
    expect(result.body).toMatchObject({ skipped: true, reason: "inbound_scope_mismatch" });
    expect(db.writes).toEqual([]);
    expect(db.rpc).not.toHaveBeenCalledWith("enqueue_agent_message_job", expect.anything());
  });
});
