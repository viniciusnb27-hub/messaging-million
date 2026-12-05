import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it, vi } from "vitest";
import {
  handoffConversationInsideEva,
  IN_EVA_HANDOFF_MESSAGE,
} from "../../supabase/functions/_shared/crmTransfer.ts";

function fakeSupabase(
  options: {
    updateError?: { message: string; code?: string } | null;
    rpcResult?: { data: unknown; error: { message: string; code?: string } | null };
  } = {},
) {
  const order: string[] = [];
  const calls: { table?: string; values?: Record<string, unknown>; eq?: [string, string] } = {};
  const rpc = vi.fn(async () => {
    order.push("rpc");
    return options.rpcResult ?? { data: { id: "lead-1" }, error: null };
  });
  const client = {
    from: (table: string) => {
      calls.table = table;
      return {
        update: (values: Record<string, unknown>) => {
          calls.values = values;
          return {
            eq: async (column: string, value: string) => {
              order.push("update");
              calls.eq = [column, value];
              return { error: options.updateError ?? null };
            },
          };
        },
      };
    },
    rpc,
  };
  return { client, calls, rpc, order };
}

describe("hand-off inside Eva (agent without transfer number)", () => {
  it("creates the lead, sends the closing line, then pauses the AI", async () => {
    const { client, calls, rpc, order } = fakeSupabase();
    const closing = vi.fn(async () => {
      order.push("closing");
    });

    const result = await handoffConversationInsideEva(client, "conv-1", closing);

    expect(result).toEqual({ ok: true, lead: { id: "lead-1" } });
    expect(order).toEqual(["rpc", "closing", "update"]);
    expect(calls.table).toBe("conversations");
    expect(calls.values).toEqual({
      status: "transferred",
      agent_paused: true,
      paused_by: "ai",
      is_waiting_reply: false,
    });
    expect(calls.eq).toEqual(["id", "conv-1"]);
    expect(rpc).toHaveBeenCalledWith("create_crm_lead_for_transfer", {
      _conversation_id: "conv-1",
    });
  });

  it("keeps the AI and promises nothing when the RPC fails", async () => {
    const { client, order } = fakeSupabase({
      rpcResult: {
        data: null,
        error: { message: 'null value in column "empresa_id"', code: "23502" },
      },
    });
    const closing = vi.fn(async () => {});

    const result = await handoffConversationInsideEva(client, "conv-1", closing);

    expect(result).toEqual({
      ok: false,
      reason: "lead_not_created",
      lead: null,
      errorCode: "23502",
      errorMessage: 'null value in column "empresa_id"',
    });
    expect(closing).not.toHaveBeenCalled();
    expect(order).toEqual(["rpc"]);
  });

  it("keeps the AI when the CRM returns no lead (CRM disabled on the agent)", async () => {
    const { client, order } = fakeSupabase({ rpcResult: { data: null, error: null } });
    const closing = vi.fn(async () => {});

    const result = await handoffConversationInsideEva(client, "conv-1", closing);

    expect(result.ok).toBe(false);
    expect(result.ok === false && result.reason).toBe("lead_not_created");
    expect(result.ok === false && result.errorCode).toBe("no_lead_returned");
    expect(closing).not.toHaveBeenCalled();
    expect(order).toEqual(["rpc"]);
  });

  it("reports a failed status update with the lead already created", async () => {
    const { client } = fakeSupabase({ updateError: { message: "boom", code: "42501" } });

    const result = await handoffConversationInsideEva(client, "conv-1");

    expect(result).toEqual({
      ok: false,
      reason: "status_update_failed",
      lead: { id: "lead-1" },
      errorCode: "42501",
      errorMessage: "boom",
    });
  });

  it("tells the lead the conversation continues on the same number", () => {
    expect(IN_EVA_HANDOFF_MESSAGE).toContain("por aqui mesmo, neste número");
  });
});

describe("process-message transfer contract", () => {
  const source = () =>
    readFile(resolve(process.cwd(), "supabase/functions/process-message/index.ts"), "utf8");

  it("keeps the external-number transfer path unchanged", async () => {
    const text = await source();
    expect(text).toContain("if (shouldTransfer && agentFull?.transfer_number && device) {");
    expect(text).toContain("const transferNum = normalizePhone(agentFull.transfer_number);");
    expect(text).toContain(
      'logEvent("lead_transferred", { conversation_id, device_id: device.id });',
    );
  });

  it("hands off inside Eva only when there is no transfer number", async () => {
    const text = await source();
    const branch = text.split("} else if (shouldTransfer && !agentFull?.transfer_number) {")[1];
    expect(branch).toBeDefined();
    const body = branch.split("// --- END_CONVERSATION detection ---")[0];

    const handoff = body.indexOf("await handoffConversationInsideEva(supabase, conversation_id,");
    const closing = body.indexOf(
      "await sendAutomaticReply(contact_number, IN_EVA_HANDOFF_MESSAGE)",
    );
    expect(handoff).toBeGreaterThan(-1);
    // The closing line is the callback the handoff runs only after the lead exists.
    expect(closing).toBeGreaterThan(handoff);
    expect(body).toContain('cleanResponse = "";');
    expect(body).toContain('"lead_transferred_in_eva"');
    expect(body).toContain('"in_eva_handoff_without_lead"');
  });
});
