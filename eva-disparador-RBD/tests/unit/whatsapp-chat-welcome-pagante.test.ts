// Boas-vindas a quem pagou sem passar pelo chat (flag eva.welcome_pagante_sem_chat, OFF).
// O banco falso espelha as regras da migration 20261120900000 (flag, dedupe por sessão paga e
// por recebimento); o que se testa aqui é o envio: flag OFF não muda nada, pagante sem chat
// recebe uma vez, quem tem chat não recebe em dobro, sem conversa ativa só conta.
import { beforeEach, describe, expect, it, vi } from "vitest";
import { CONVERSATION } from "./helpers/whatsapp-chat-fake-world";

const mock = vi.hoisted(() => ({
  log: vi.fn(),
  deliver: vi.fn(async () => undefined),
}));
vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  logEvent: mock.log,
  getDeviceCredentials: async () => ({ api_url: "https://provider.invalid" }),
}));
vi.mock("../../supabase/functions/_shared/messageDelivery.ts", () => ({
  deliverTextMessage: mock.deliver,
}));
vi.mock("../../supabase/functions/_shared/blacklist.ts", () => ({
  readBlacklistRows: async () => ({ data: [], error: null }),
  blacklistPhoneMatches: () => false,
}));
vi.mock("../../supabase/functions/_shared/patient-origin.ts", () => ({
  configuredPatientOrigin: () => "https://portal.test",
}));

import { runWhatsAppChatFollowups } from "../../supabase/functions/_shared/whatsapp-chat-followup";

const EMPRESA = "e0000000-0000-4000-8000-000000000001";
const conv = (n: number) => `${CONVERSATION.slice(0, -1)}${n}`;

type Payer = {
  entitlement: string;
  conversation: string | null;
  chatSession: { id: string; welcomeSent: boolean } | null;
  welcomeSent: boolean;
};

function world(payers: Payer[], flagNova: boolean) {
  const w = { payers, flagNova, marks: [] as string[] };
  const rpc = async (fn: string, args: Record<string, unknown> = {}) => {
    if (fn === "eva_whatsapp_chat_followup_candidates") {
      const rows: unknown[] = [];
      for (const p of w.payers) {
        if (p.chatSession && !p.chatSession.welcomeSent && p.conversation)
          rows.push({
            session_id: p.chatSession.id,
            conversation_id: p.conversation,
            empresa_id: EMPRESA,
            kind: "WELCOME",
            step: "PAID",
          });
        else if (w.flagNova && !p.chatSession && !p.welcomeSent && p.conversation)
          rows.push({
            session_id: p.entitlement,
            conversation_id: p.conversation,
            empresa_id: EMPRESA,
            kind: "WELCOME_PAID",
            step: "PAID",
          });
      }
      return { data: rows, error: null };
    }
    if (fn === "eva_welcome_pagante_sem_conversa_count")
      return {
        data: w.flagNova
          ? w.payers.filter((p) => !p.chatSession && !p.welcomeSent && !p.conversation).length
          : 0,
        error: null,
      };
    if (fn === "eva_followup_send_gate") return { data: { allowed: true }, error: null };
    if (fn === "eva_whatsapp_contact_blocked") return { data: false, error: null };
    if (fn === "eva_whatsapp_chat_followup_mark") {
      w.marks.push(`${args.p_kind}:${args.p_session_id}`);
      if (args.p_kind === "WELCOME_PAID") {
        const p = w.payers.find(
          (x) => x.entitlement === args.p_session_id && !x.chatSession && x.conversation,
        );
        if (!w.flagNova || !p || p.welcomeSent) return { data: false, error: null };
        p.welcomeSent = true;
        return { data: true, error: null };
      }
      const p = w.payers.find((x) => x.chatSession?.id === args.p_session_id);
      if (!p?.chatSession || p.chatSession.welcomeSent) return { data: false, error: null };
      p.chatSession.welcomeSent = true;
      return { data: true, error: null };
    }
    return { data: null, error: { code: "PGRST202" } };
  };
  const rows: Record<string, (id?: string) => unknown> = {
    conversations: (id) => ({
      id,
      device_id: "d0000000-0000-4000-8000-000000000001",
      contact_number: "5511999000401",
      status: "active",
      agent_paused: false,
      agents: { id: "a1", status: "active", user_id: "u1" },
    }),
    devices: () => ({
      id: "d0000000-0000-4000-8000-000000000001",
      provider: "uazapi",
      instance_name: "x",
      status: "connected",
    }),
    messages: () => [{ content: "oi" }],
  };
  const from = (table: string) => {
    let id: string | undefined;
    const chain: Record<string, unknown> = {
      select: () => chain,
      eq: (col: string, v: string) => {
        if (col === "id") id = v;
        return chain;
      },
      order: () => chain,
      limit: () => Promise.resolve({ data: rows[table](id), error: null }),
      maybeSingle: () => Promise.resolve({ data: rows[table](id), error: null }),
    };
    return chain;
  };
  return { w, supabase: { rpc, from } as never };
}

const sentTexts = () => mock.deliver.mock.calls.map((c) => c[2] as string);

describe("WELCOME para pagante sem chat", () => {
  beforeEach(() => {
    mock.log.mockClear();
    mock.deliver.mockClear();
  });

  it("flag nova OFF: nada muda (só o WELCOME antigo de quem tem sessão)", async () => {
    const { supabase } = world(
      [
        { entitlement: "e1", conversation: conv(1), chatSession: null, welcomeSent: false },
        {
          entitlement: "e2",
          conversation: conv(2),
          chatSession: { id: "s2", welcomeSent: false },
          welcomeSent: false,
        },
      ],
      false,
    );
    const r = await runWhatsAppChatFollowups(supabase);
    expect(r.sent).toBe(1);
    expect(mock.deliver.mock.calls[0][0]).toMatchObject({
      idempotencyKey: "whatsapp-chat-followup:s2:WELCOME:PAID",
    });
    expect(mock.log).not.toHaveBeenCalledWith(
      "followup_engine_welcome_pagante_sem_conversa",
      expect.anything(),
    );
  });

  it("pagante sem chat recebe uma vez, com o link do portal", async () => {
    const { supabase, w } = world(
      [{ entitlement: "e1", conversation: conv(1), chatSession: null, welcomeSent: false }],
      true,
    );
    expect((await runWhatsAppChatFollowups(supabase)).sent).toBe(1);
    expect((await runWhatsAppChatFollowups(supabase)).sent).toBe(0);
    expect(sentTexts()).toHaveLength(1);
    expect(sentTexts()[0]).toContain("Pagamento confirmado");
    expect(sentTexts()[0]).toContain("https://portal.test");
    expect(mock.deliver.mock.calls[0][0]).toMatchObject({
      idempotencyKey: "whatsapp-chat-followup:e1:WELCOME_PAID:PAID",
      source: "followup",
    });
    expect(w.marks).toEqual(["WELCOME_PAID:e1"]);
  });

  it("quem tem chat não recebe duas vezes", async () => {
    const { supabase } = world(
      [
        {
          entitlement: "e2",
          conversation: conv(2),
          chatSession: { id: "s2", welcomeSent: false },
          welcomeSent: false,
        },
      ],
      true,
    );
    expect((await runWhatsAppChatFollowups(supabase)).sent).toBe(1);
    expect((await runWhatsAppChatFollowups(supabase)).sent).toBe(0);
    expect(mock.deliver).toHaveBeenCalledTimes(1);
    expect(mock.deliver.mock.calls[0][0]).toMatchObject({
      idempotencyKey: "whatsapp-chat-followup:s2:WELCOME:PAID",
    });
  });

  it("sem conversa ativa não envia nada, só conta", async () => {
    const { supabase, w } = world(
      [{ entitlement: "e3", conversation: null, chatSession: null, welcomeSent: false }],
      true,
    );
    const r = await runWhatsAppChatFollowups(supabase);
    expect(r.sent).toBe(0);
    expect(mock.deliver).not.toHaveBeenCalled();
    expect(w.marks).toEqual([]);
    expect(mock.log).toHaveBeenCalledWith("followup_engine_welcome_pagante_sem_conversa", {
      count: 1,
    });
  });

  it("mantém as travas: gate fechado adia e não marca", async () => {
    const { supabase, w } = world(
      [{ entitlement: "e1", conversation: conv(1), chatSession: null, welcomeSent: false }],
      true,
    );
    const base = supabase as unknown as {
      rpc: (fn: string, a?: Record<string, unknown>) => Promise<unknown>;
    };
    const closed = {
      ...base,
      rpc: (fn: string, a?: Record<string, unknown>) =>
        fn === "eva_followup_send_gate"
          ? Promise.resolve({ data: { allowed: false }, error: null })
          : base.rpc(fn, a),
    } as never;
    const r = await runWhatsAppChatFollowups(closed);
    expect(r).toEqual({ sent: 0, deferred: 1 });
    expect(w.marks).toEqual([]);
  });
});
