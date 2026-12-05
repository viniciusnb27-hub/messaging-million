import { describe, expect, it } from "vitest";
import {
  campaignReplyPhoneCandidates,
  hasCampaignReplyContext,
  resolveCampaignReplyLink,
} from "../../supabase/functions/_shared/campaignReply.ts";

type Row = Record<string, any>;

// Minimal in-memory PostgREST builder: enough filters for campaignReply.ts.
function fakeSupabase(tables: Record<string, Row[]>) {
  const calls: Array<{ table: string; filters: string[] }> = [];
  const from = (table: string) => {
    const filters: string[] = [];
    const predicates: Array<(row: Row) => boolean> = [];
    let orderBy: { column: string; ascending: boolean } | null = null;
    let limit: number | null = null;
    calls.push({ table, filters });
    const run = () => {
      let rows = (tables[table] ?? []).filter((row) => predicates.every((test) => test(row)));
      if (orderBy) {
        const { column, ascending } = orderBy;
        rows = [...rows].sort((a, b) => {
          const left = a[column] ?? "";
          const right = b[column] ?? "";
          return (left < right ? -1 : left > right ? 1 : 0) * (ascending ? 1 : -1);
        });
      }
      return limit === null ? rows : rows.slice(0, limit);
    };
    const builder: any = {
      select: () => builder,
      eq: (column: string, value: unknown) => {
        filters.push(`eq:${column}`);
        predicates.push((row) => row[column] === value);
        return builder;
      },
      in: (column: string, values: unknown[]) => {
        filters.push(`in:${column}`);
        predicates.push((row) => values.includes(row[column]));
        return builder;
      },
      gte: (column: string, value: string) => {
        filters.push(`gte:${column}`);
        predicates.push((row) => row[column] != null && row[column] >= value);
        return builder;
      },
      order: (column: string, options?: { ascending?: boolean }) => {
        orderBy = { column, ascending: options?.ascending ?? true };
        return builder;
      },
      limit: (count: number) => {
        limit = count;
        return builder;
      },
      maybeSingle: async () => ({ data: run()[0] ?? null, error: null }),
      then: (resolve: (value: { data: Row[]; error: null }) => unknown) =>
        Promise.resolve({ data: run(), error: null }).then(resolve),
    };
    return builder;
  };
  return { client: { from }, calls };
}

const AGENT = "agent-4";
const DEVICE = "chip01";
const EARLY_PHONE = "5541991110000";

// 60 sends on the same chip, two days ago; the contact we care about was the very first one.
const SENT_BASE = Date.now() - 2 * 86_400_000;
function campaignState() {
  const blast_contacts: Row[] = Array.from({ length: 60 }, (_, index) => ({
    id: `contact-${index}`,
    campaign_id: index < 30 ? "campaign-a" : "campaign-b",
    phone: index === 0 ? EARLY_PHONE : `55419922${String(index).padStart(5, "0")}`,
    sent_device_id: DEVICE,
    status: "sent",
    sent_at: new Date(SENT_BASE + index * 1_000).toISOString(),
  }));
  return {
    blast_campaigns: [
      { id: "campaign-a", agent_id: AGENT },
      { id: "campaign-b", agent_id: AGENT },
      { id: "campaign-other", agent_id: "agent-other" },
    ],
    blast_contacts,
  };
}

describe("resolveCampaignReplyLink", () => {
  it("matches a campaign contact sent long before the chip's last 25 sends", async () => {
    const { client, calls } = fakeSupabase(campaignState());
    const link = await resolveCampaignReplyLink(client, {
      agentId: AGENT,
      deviceId: DEVICE,
      contactNumber: `${EARLY_PHONE}@s.whatsapp.net`,
    });

    expect(link).toEqual({ campaignId: "campaign-a", blastContactId: "contact-0" });
    const contactQuery = calls.find((call) => call.table === "blast_contacts");
    expect(contactQuery?.filters).toEqual(
      expect.arrayContaining([
        "in:campaign_id",
        "eq:sent_device_id",
        "in:phone",
        "in:status",
        "gte:sent_at",
      ]),
    );
  });

  it("matches legacy JID and 12-digit stored phones for the same contact", async () => {
    const state = campaignState();
    state.blast_contacts[0].phone = "554191110000@s.whatsapp.net";
    const { client } = fakeSupabase(state);

    await expect(
      resolveCampaignReplyLink(client, {
        agentId: AGENT,
        deviceId: DEVICE,
        contactNumber: EARLY_PHONE,
      }),
    ).resolves.toEqual({ campaignId: "campaign-a", blastContactId: "contact-0" });
  });

  it("returns the most recent send when the contact was in two campaigns", async () => {
    const state = campaignState();
    state.blast_contacts[45].phone = EARLY_PHONE;
    const { client } = fakeSupabase(state);

    await expect(
      resolveCampaignReplyLink(client, {
        agentId: AGENT,
        deviceId: DEVICE,
        contactNumber: EARLY_PHONE,
      }),
    ).resolves.toEqual({ campaignId: "campaign-b", blastContactId: "contact-45" });
  });

  it("ignores a campaign sent more than 7 days ago (G5, #719)", async () => {
    const state = campaignState();
    state.blast_contacts[0].sent_at = new Date(Date.now() - 8 * 86_400_000).toISOString();
    const { client } = fakeSupabase(state);

    await expect(
      resolveCampaignReplyLink(client, {
        agentId: AGENT,
        deviceId: DEVICE,
        contactNumber: EARLY_PHONE,
      }),
    ).resolves.toBeNull();
  });

  it("stays fail-closed for another device, another agent or an unsent contact", async () => {
    const otherDevice = campaignState();
    otherDevice.blast_contacts[0].sent_device_id = "chip02";
    const otherAgent = campaignState();
    otherAgent.blast_contacts[0].campaign_id = "campaign-other";
    const unsent = campaignState();
    unsent.blast_contacts[0].status = "error";

    for (const state of [otherDevice, otherAgent, unsent]) {
      const { client } = fakeSupabase(state);
      await expect(
        resolveCampaignReplyLink(client, {
          agentId: AGENT,
          deviceId: DEVICE,
          contactNumber: EARLY_PHONE,
        }),
      ).resolves.toBeNull();
    }
  });

  it("builds every stored representation of one phone", () => {
    expect(campaignReplyPhoneCandidates("554191110000")).toEqual([
      "5541991110000",
      "5541991110000@s.whatsapp.net",
      "554191110000",
      "554191110000@s.whatsapp.net",
    ]);
    expect(campaignReplyPhoneCandidates("")).toEqual([]);
  });
});

describe("hasCampaignReplyContext", () => {
  const conversation = {
    id: "conv-1",
    agent_id: AGENT,
    device_id: DEVICE,
    contact_number: EARLY_PHONE,
    campaign_id: "campaign-a",
    blast_contact_id: "contact-0",
  };

  it("trusts the persisted link after more than 25 later sends on the chip", async () => {
    const { client, calls } = fakeSupabase({ ...campaignState(), conversations: [conversation] });

    await expect(
      hasCampaignReplyContext(client, {
        agentId: AGENT,
        deviceId: DEVICE,
        conversationId: "conv-1",
      }),
    ).resolves.toBe(true);
    const contactQuery = calls.find((call) => call.table === "blast_contacts");
    expect(contactQuery?.filters).toEqual(
      expect.arrayContaining(["eq:id", "eq:campaign_id", "eq:sent_device_id", "in:status"]),
    );
  });

  it("rejects a persisted link that no longer proves the campaign send", async () => {
    const cases: Array<(state: ReturnType<typeof campaignState>, conv: Row) => void> = [
      (state) => (state.blast_contacts[0].sent_device_id = "chip02"),
      (state) => (state.blast_contacts[0].status = "error"),
      (state) => (state.blast_contacts[0].phone = "5541999999999"),
      (state) => (state.blast_campaigns[0].agent_id = "agent-other"),
      (_state, conv) => (conv.blast_contact_id = null),
      (_state, conv) => (conv.device_id = "chip02"),
    ];
    for (const mutate of cases) {
      const state = campaignState();
      const conv = { ...conversation };
      mutate(state, conv);
      const { client } = fakeSupabase({ ...state, conversations: [conv] });
      await expect(
        hasCampaignReplyContext(client, {
          agentId: AGENT,
          deviceId: DEVICE,
          conversationId: "conv-1",
        }),
      ).resolves.toBe(false);
    }
  });
});
