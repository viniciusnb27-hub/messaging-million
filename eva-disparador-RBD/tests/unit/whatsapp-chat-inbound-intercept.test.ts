// MobiMedical pelo WhatsApp: o webhook (dispatchInboundMessage, comum a UAZAPI, Evolution e
// WhatsApp oficial) tira CPF, PIN e nascimento do texto ANTES de gravar a mensagem. O que
// vai para a tabela messages (o histórico que a IA lê) já é o marcador.
import { beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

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

const conversation = {
  id: "conv-1",
  empresa_id: "empresa-1",
  agent_id: "agent",
  device_id: "chip01",
  instance_name: "chip01",
  contact_number: "5511988887777",
  contact_name: "Maria",
  status: "active",
  agent_paused: false,
  is_waiting_reply: false,
  campaign_id: null,
  blast_contact_id: null,
};

type Context = { data: unknown; error: unknown };

function fakeDb(context: Context) {
  const inserted: Array<Record<string, unknown>> = [];
  const from = (table: string) => {
    const result = () => {
      if (table === "conversations") return { data: conversation, error: null };
      if (table === "agents")
        return {
          data: { id: "agent", user_id: "user", status: "active", type: "receptive" },
          error: null,
        };
      if (table === "blacklist") return { data: [], error: null };
      return { data: null, error: null };
    };
    const query: Record<string, unknown> = {};
    Object.assign(query, {
      eq: () => query,
      is: () => query,
      in: () => query,
      gt: () => query,
      order: () => query,
      limit: () => query,
      range: () => query,
      select: () => query,
      maybeSingle: async () => result(),
      then: (resolve: (v: unknown) => unknown, reject: (e: unknown) => unknown) =>
        Promise.resolve(result()).then(resolve, reject),
      update: () => query,
      insert: (payload: Record<string, unknown>) => {
        inserted.push({ table, ...payload });
        return {
          select: () => ({
            maybeSingle: async () => ({
              data: { id: "msg-1", conversation_id: "conv-1" },
              error: null,
            }),
          }),
        };
      },
    });
    return query;
  };
  const rpc = vi.fn(async (name: string, _args?: Record<string, unknown>) => {
    switch (name) {
      case "eva_whatsapp_chat_intercept_context":
        return context;
      case "resolve_inbound_route":
        return {
          data: { conversation_id: "conv-1", agent_id: "agent", routing_conflict: false },
          error: null,
        };
      case "eva_inbound_reply_queue_allowed":
        return { data: true, error: null };
      case "enqueue_agent_message_job":
        return { data: "job-1", error: null };
      case "eva_record_inbound_optout":
        return { data: { recorded: true }, error: null };
      default:
        return { data: null, error: null };
    }
  });
  return { inserted, from, rpc };
}

const send = (db: ReturnType<typeof fakeDb>, content: string) =>
  dispatchInboundMessage({
    supabase: db,
    device: { id: "chip01" },
    instanceName: "chip01",
    contactNumber: "5511988887777",
    contactName: "Maria",
    content,
    externalMessageId: "wamid-1",
    logSource: "test",
  });

const storedContent = (db: ReturnType<typeof fakeDb>) =>
  db.inserted.filter((row) => row.table === "messages").map((row) => row.content);

const on = (step: string | null) => ({
  data: { enabled: true, active: step !== null, step },
  error: null,
});

describe("MobiMedical pelo WhatsApp: interceptação antes de gravar", () => {
  it("CPF no passo do CPF: grava o marcador, lacra o valor e segue para a fila", async () => {
    const db = fakeDb(on("ASK_CPF"));
    const result = await send(db, "529.982.247-25");
    expect(storedContent(db)).toEqual(["[CPF recebido]"]);
    expect(db.rpc).toHaveBeenCalledWith("eva_whatsapp_chat_seal", {
      p_message_id: "msg-1",
      p_kind: "CPF",
      p_value: "52998224725",
    });
    expect(result.body).toMatchObject({ queued: true, job_id: "job-1" });
    expect(
      JSON.stringify(db.rpc.mock.calls.filter(([fn]) => fn !== "eva_whatsapp_chat_seal")),
    ).not.toContain("52998224725");
  });

  it("CPF fora de um passo também sai do texto quando a flag está ligada", async () => {
    const db = fakeDb(on(null));
    await send(db, "oi, meu cpf é 52998224725 e quero um plano");
    expect(storedContent(db)).toEqual(["oi, meu cpf é [CPF recebido] e quero um plano"]);
  });

  it("PIN e nascimento: só o marcador fica gravado", async () => {
    const pin = fakeDb(on("PIN_CONFIRM"));
    await send(pin, "4821");
    expect(storedContent(pin)).toEqual(["[PIN recebido]"]);
    expect(pin.rpc).toHaveBeenCalledWith("eva_whatsapp_chat_seal", {
      p_message_id: "msg-1",
      p_kind: "PIN",
      p_value: "4821",
    });
    const birth = fakeDb(on("ASK_BIRTH_DATE"));
    await send(birth, "14/07/1983");
    expect(storedContent(birth)).toEqual(["[data de nascimento recebida]"]);
  });

  it("'cancelar' durante o cadastro cancela o passo, não vira descadastro", async () => {
    const db = fakeDb(on("ASK_NAME"));
    const result = await send(db, "cancelar");
    expect(result.body).toMatchObject({ queued: true });
    expect(db.rpc).not.toHaveBeenCalledWith("eva_record_inbound_optout", expect.anything());
  });

  it("SAIR durante o cadastro descadastra e apaga o rascunho do cadastro", async () => {
    const db = fakeDb(on("ASK_CPF"));
    const result = await send(db, "SAIR");
    expect(result.body).toMatchObject({ reason: "optout" });
    expect(db.rpc).toHaveBeenCalledWith("eva_whatsapp_chat_session_save", {
      p_conversation_id: "conv-1",
      p_patch: { cancel: true },
    });
  });

  it("flag desligada ou banco sem a migration: o texto passa intacto (como hoje)", async () => {
    for (const context of [
      { data: { enabled: false }, error: null },
      { data: null, error: { code: "PGRST202" } },
    ]) {
      const db = fakeDb(context);
      await send(db, "meu cpf é 52998224725");
      expect(storedContent(db)).toEqual(["meu cpf é 52998224725"]);
      expect(db.rpc).not.toHaveBeenCalledWith("eva_whatsapp_chat_seal", expect.anything());
    }
  });

  it("sem conseguir ler a flag, nada é gravado: o webhook falha e o provedor reenvia", async () => {
    const db = fakeDb({ data: null, error: { code: "57014", message: "timeout" } });
    await expect(send(db, "529.982.247-25")).rejects.toThrow("whatsapp_chat_intercept_unavailable");
    expect(storedContent(db)).toEqual([]);
  });
});
