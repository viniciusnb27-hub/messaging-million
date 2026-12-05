import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import vm from "node:vm";
import ts from "typescript";
import { beforeAll, describe, expect, it, vi } from "vitest";
import { canonicalPhone } from "../../supabase/functions/_shared/phone";

class SyntheticProviderError extends Error {
  readonly status: number;
  readonly code: string;

  constructor(status: number, _unused: string, message: string, details: Record<string, string>) {
    super(message);
    this.status = status;
    this.code = details.code;
  }
}

type Guard = (context: Record<string, unknown>, destination: string) => Promise<void>;
let assertWhatsAppDeliveryAllowed: Guard;

beforeAll(async () => {
  const file = await readFile(
    resolve(process.cwd(), "supabase/functions/_shared/messageDelivery.ts"),
    "utf8",
  );
  const start = file.indexOf("export type DeliverySource");
  if (start < 0) throw new Error("messageDelivery helper boundary not found");
  const output = ts.transpileModule(
    `${file.slice(start).replaceAll("export ", "")}\nglobalThis.__guard = assertWhatsAppDeliveryAllowed;`,
    { compilerOptions: { module: ts.ModuleKind.None, target: ts.ScriptTarget.ES2022 } },
  ).outputText;
  const context = {
    ProviderError: SyntheticProviderError,
    sendText: vi.fn(),
    sendMedia: vi.fn(),
    logEvent: vi.fn(),
    hasCampaignReplyContext: vi.fn(),
    evaluateSalvyDeviceDispatchReadiness: async () => ({ ready: true }),
    canonicalPhone,
    crypto,
    TextEncoder,
    Uint8Array,
    globalThis: {},
  };
  vm.runInNewContext(output, context);
  assertWhatsAppDeliveryAllowed = (context.globalThis as { __guard: Guard }).__guard;
});

const CONTACT = "5541999990000";

type Tables = {
  assignment?: { empresa_id: string } | null;
  conversation?: Record<string, unknown> | null;
  inbound?: unknown[];
  suppressions?: unknown[];
  effectAllowed?: boolean;
};

function service(tables: Tables) {
  const rpc = vi.fn(async (name: string) => {
    if (name === "eva_external_effect_allowed")
      return { data: tables.effectAllowed ?? true, error: null };
    return { data: false, error: null };
  });
  const from = vi.fn((table: string) => {
    const result = () => {
      if (table === "device_empresa_assignments")
        return { data: tables.assignment ?? null, error: null };
      if (table === "conversations") return { data: tables.conversation ?? null, error: null };
      if (table === "messages") return { data: tables.inbound ?? [], error: null };
      if (table === "crm_contact_suppressions")
        return { data: tables.suppressions ?? [], error: null };
      return { data: null, error: null };
    };
    const query: Record<string, any> = {};
    for (const method of ["select", "eq", "is", "in", "limit"]) query[method] = () => query;
    query.maybeSingle = async () => result();
    query.then = (done: (value: unknown) => unknown) => Promise.resolve(result()).then(done);
    return query;
  });
  return { from, rpc };
}

const eligible = (): Tables => ({
  assignment: { empresa_id: "empresa-1" },
  conversation: {
    id: "conversation-1",
    empresa_id: "empresa-1",
    device_id: "device-1",
    contact_number: CONTACT,
    agent_paused: true,
    archived_at: null,
  },
  inbound: [{ id: "message-1" }],
  suppressions: [],
});

const manual = (svc: unknown) => ({
  service: svc,
  device: { id: "device-1" },
  conversationId: "conversation-1",
  source: "manual",
  idempotencyKey: "manual:aaaaaaaaaaaaaaaa",
});

describe("manual inbox reply delivery guard", () => {
  it("lets a seller answer a paused conversation the contact started on this chip", async () => {
    const svc = service(eligible());
    await expect(assertWhatsAppDeliveryAllowed(manual(svc), CONTACT)).resolves.toBe("default");
    // The campaign destination allowlist is not consulted for a manual reply.
    expect(svc.rpc).not.toHaveBeenCalledWith("eva_whatsapp_destination_allowed", expect.anything());
    expect(svc.rpc).toHaveBeenCalledWith("eva_external_effect_allowed", {
      p_effect: "whatsapp",
      p_empresa_id: "empresa-1",
    });
  });

  it("accepts the 12-digit form of the same contact", async () => {
    const svc = service(eligible());
    await expect(assertWhatsAppDeliveryAllowed(manual(svc), "554199990000")).resolves.toBe(
      "default",
    );
  });

  it.each([
    ["WhatsApp effect closed for the tenant", { effectAllowed: false }, "external_effect_disabled"],
    ["device without tenant", { assignment: null }, "external_effect_assignment_missing"],
    ["AI still answering", { agent_paused: false }, "manual_reply_not_eligible"],
    ["conversation of another chip", { device_id: "device-2" }, "manual_reply_not_eligible"],
    ["conversation of another tenant", { empresa_id: "empresa-2" }, "manual_reply_not_eligible"],
    ["archived conversation", { archived_at: "2026-10-18T00:00:00Z" }, "manual_reply_not_eligible"],
    ["contact never wrote to this chip", { inbound: [] }, "manual_reply_without_inbound"],
    ["opted-out contact", { suppressions: [{ id: "s-1" }] }, "manual_reply_destination_suppressed"],
  ])("refuses: %s", async (_label, change, code) => {
    const tables = eligible();
    const { effectAllowed, assignment, inbound, suppressions, ...conversation } = change as Record<
      string,
      any
    >;
    if (effectAllowed !== undefined) tables.effectAllowed = effectAllowed;
    if (assignment !== undefined) tables.assignment = assignment;
    if (inbound !== undefined) tables.inbound = inbound;
    if (suppressions !== undefined) tables.suppressions = suppressions;
    tables.conversation = { ...tables.conversation, ...conversation };
    await expect(
      assertWhatsAppDeliveryAllowed(manual(service(tables)), CONTACT),
    ).rejects.toMatchObject({ status: 423, code });
  });

  it("refuses a destination other than the conversation contact", async () => {
    await expect(
      assertWhatsAppDeliveryAllowed(manual(service(eligible())), "5541988887777"),
    ).rejects.toMatchObject({ code: "manual_reply_destination_mismatch" });
  });

  it("keeps the campaign destination allowlist for non-manual sends", async () => {
    const svc = service(eligible());
    await expect(
      assertWhatsAppDeliveryAllowed({ ...manual(svc), source: "followup" }, CONTACT),
    ).rejects.toMatchObject({ code: "whatsapp_destination_not_allowed" });
  });
});
