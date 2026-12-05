import { beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { formatUnroutedReason } from "@/lib/eva/unrouted-inbound";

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

type Options = {
  route?: { conversation_id: string | null; agent_id: string | null; route_reason: string };
  agent?: Record<string, unknown> | null;
  recordResult?: { data: unknown; error: { code?: string } | null };
};

function fakeDb({
  route = {
    conversation_id: null,
    agent_id: null,
    route_reason: "inactive_conversation_no_product_agent",
  },
  agent = null,
  recordResult = { data: "unrouted-1", error: null },
}: Options = {}) {
  const writes: string[] = [];
  const from = (table: string) => {
    const result = () =>
      table === "agents"
        ? { data: agent, error: null }
        : table === "blacklist"
          ? { data: [], error: null }
          : { data: null, error: null };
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
        return query;
      },
    };
    return query;
  };
  const rpc = vi.fn(async (name: string) => {
    if (name === "resolve_inbound_route")
      return { data: { ...route, routing_conflict: false }, error: null };
    if (name === "eva_inbound_unrouted_record") return recordResult;
    return { data: null, error: null };
  });
  return { writes, from, rpc };
}

const message = (db: ReturnType<typeof fakeDb>) => ({
  supabase: db,
  device: { id: "chip01" },
  instanceName: "chip01",
  contactNumber: "5541999990001",
  contactName: "Maria",
  content: "Oi, quero saber da telemedicina",
  externalMessageId: "wamid-1",
  logSource: "uazapi",
});

describe("inbound message without an agent goes to the Inbox queue", () => {
  it("records a spontaneous message on a chip without receptive agent", async () => {
    const db = fakeDb();

    const result = await dispatchInboundMessage(message(db));

    expect(result.body).toMatchObject({
      ok: true,
      message: "No active agent",
      unrouted_id: "unrouted-1",
    });
    expect(db.rpc).toHaveBeenCalledWith("eva_inbound_unrouted_record", {
      p_device_id: "chip01",
      p_external_message_id: "wamid-1",
      p_instance_name: "chip01",
      p_contact_number: "5541999990001",
      p_contact_name: "Maria",
      p_content: "Oi, quero saber da telemedicina",
      p_media_url: null,
      p_media_type: null,
      p_reason: "no_route_agent",
    });
    // No conversation, message or AI job is created for it.
    expect(db.writes).toEqual([]);
    expect(db.rpc).not.toHaveBeenCalledWith("enqueue_agent_message_job", expect.anything());
  });

  it("records the message when the routed agent no longer exists", async () => {
    const db = fakeDb({
      route: { conversation_id: null, agent_id: "gone", route_reason: "blast" },
    });

    await dispatchInboundMessage(message(db));

    expect(db.rpc).toHaveBeenCalledWith(
      "eva_inbound_unrouted_record",
      expect.objectContaining({ p_reason: "missing_agent" }),
    );
  });

  it("records the message when the routed agent is inactive", async () => {
    const db = fakeDb({
      route: { conversation_id: null, agent_id: "a3", route_reason: "blast" },
      agent: { id: "a3", user_id: "u", status: "inactive", type: "prospecting" },
    });

    await dispatchInboundMessage(message(db));

    expect(db.rpc).toHaveBeenCalledWith(
      "eva_inbound_unrouted_record",
      expect.objectContaining({ p_reason: "inactive_agent" }),
    );
    expect(db.writes).toEqual([]);
  });

  it("keeps acknowledging the webhook when the queue write fails, and logs it", async () => {
    const db = fakeDb({ recordResult: { data: null, error: { code: "42883" } } });

    const result = await dispatchInboundMessage(message(db));

    expect(result.body).toMatchObject({ ok: true, unrouted_id: null });
    expect(mock.log).toHaveBeenCalledWith(
      "uazapi_unrouted_record_failed",
      expect.objectContaining({ reason: "no_route_agent", error_code: "42883" }),
    );
  });

  it("explains each reason to the person in the Inbox", () => {
    expect(formatUnroutedReason("no_route_agent")).toContain("Atendimento pelo WhatsApp");
    expect(formatUnroutedReason("whatever")).toBe("Sem agente para responder.");
  });
});
