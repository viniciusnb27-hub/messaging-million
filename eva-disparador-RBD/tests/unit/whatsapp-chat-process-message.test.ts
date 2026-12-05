// MobiMedical pelo WhatsApp dentro da Edge process-message de verdade (banco, WhatsApp e
// OpenAI falsos). O histórico usado aqui é exatamente o que o webhook grava
// (classifySensitiveInbound): prova que CPF e PIN nunca chegam ao corpo enviado à OpenAI e
// que os passos sensíveis respondem sem chamar a IA.
import { createHmac } from "node:crypto";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { classifySensitiveInbound } from "../../supabase/functions/_shared/whatsapp-chat-sensitive";

type Handler = (request: Request) => Promise<Response>;
type Row = Record<string, unknown>;
type LlmBody = { model: string; messages: Array<{ role: string; content: string }> };

const AGENT_ID = "6bffe308-48d7-45d6-84ab-883035fe3231";
const CONVERSATION_ID = "c0000000-0000-4000-8000-0000000000c2";
const DEVICE_ID = "d0000000-0000-4000-8000-0000000000c2";
const CPF_DIGITS = "52998224725";
const PEPPER = "pepper-de-teste-com-mais-de-32-caracteres";

const m = vi.hoisted(() => ({
  handler: null as ((request: Request) => Promise<Response>) | null,
  env: {} as Record<string, string>,
  history: [] as Array<{ id: string; role: string; content: string }>,
  conversation: {} as Record<string, unknown>,
  job: null as Record<string, unknown> | null,
  sent: [] as string[],
  sentTo: [] as string[],
  failTo: null as string | null,
  economy: null as Record<string, unknown> | null,
  llmReplies: [] as string[],
  llmBodies: [] as Array<{ model: string; messages: Array<{ role: string; content: string }> }>,
  llmReply: "",
  chatEnabled: true,
  chatSession: null as Record<string, unknown> | null,
  sealed: new Map<string, { kind: string; value: string }>(),
  saves: [] as Array<Record<string, unknown>>,
  video: vi.fn(),
  consultaState: null as Record<string, unknown> | null,
  vagasCalls: 0,
  contexts: [] as Array<Record<string, unknown>>,
  firstAccess: vi.fn(),
  vendaPix: false,
}));

vi.mock("https://deno.land/std@0.168.0/http/server.ts", () => ({
  serve: (handler: Handler) => {
    m.handler = handler;
  },
}));
vi.mock("https://esm.sh/@supabase/supabase-js@2.49.4", () => ({
  createClient: () => fakeSupabase(),
}));
vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  corsHeaders: () => ({}),
  handlePreflight: () => null,
  requireGatewayVerifiedServiceRoleToken: async () => undefined,
  getAgentLlmCredential: async () => null,
  getDeviceCredentials: async () => ({}),
  logEvent: () => undefined,
}));
vi.mock("../../supabase/functions/_shared/whatsappProvider.ts", () => ({
  ProviderError: class ProviderError extends Error {},
  getInstanceStatus: async () => ({
    diagnostic: { canSend: true, providerStatus: "open", state: "open", category: null },
  }),
}));
vi.mock("../../supabase/functions/_shared/messageDelivery.ts", () => ({
  assertWhatsAppDeliveryAllowed: async () => undefined,
  recoverAgentJobDeliveries: async () => ({ retryGeneration: 0, terminal: false, recovered: 0 }),
  agentJobDeliveryKey: (job: string, generation: number, sequence: number) =>
    `agent:${job}:${generation}:${sequence}`,
  deliverTextMessage: async (context: unknown, number: string, text: string) => {
    m.contexts.push({ number, ...(context as Record<string, unknown>) });
    if (m.failTo && number.includes(m.failTo))
      throw Object.assign(new Error("destination not allowed"), {
        code: "whatsapp_destination_not_allowed",
      });
    m.sentTo.push(number);
    m.sent.push(text);
    return { ok: true, raw: {} };
  },
  deliverMediaMessage: async () => ({ ok: true, raw: {} }),
  deliverEphemeralAudioMessage: async () => ({ ok: true, raw: {} }),
}));
vi.mock("../../supabase/functions/_shared/elevenlabs-tts.ts", () => ({
  generateSpeechWithElevenLabs: async () => ({ status: "skipped", reason: "test" }),
}));
vi.mock("../../supabase/functions/_shared/mobmedical.ts", () => ({
  getMedicalApiToken: () => "provider-token",
  getMedicalConfigFromEnv: () => {
    throw new Error("legacy provider closed");
  },
}));
vi.mock("../../supabase/functions/_shared/clinic-whatsapp-video-session.ts", async (original) => ({
  ...(await original<object>()),
  issueWhatsAppVideoSession: (args: unknown) => m.video(args),
}));
vi.mock("../../supabase/functions/_shared/crmTransfer.ts", () => ({
  IN_EVA_HANDOFF_MESSAGE: "Vou passar sua conversa para uma pessoa da equipe.",
  createCrmLeadForTransfer: async () => undefined,
  appendLeadHandoffNote: async () => undefined,
  handoffConversationInsideEva: async () => ({ ok: true }),
}));
vi.mock("../../supabase/functions/_shared/campaignReply.ts", () => ({
  hasCampaignReplyContext: async () => false,
}));
vi.mock("../../supabase/functions/_shared/blacklist.ts", () => ({
  readBlacklistRows: async () => ({ data: [] }),
}));
vi.mock("../../supabase/functions/_shared/optout.ts", async (original) => ({
  ...(await original<object>()),
  persistInboundOptout: async () => undefined,
  hasScheduledAppointment: async () => false,
}));
vi.mock("../../supabase/functions/_shared/telemetry.ts", () => ({
  createTelemetry: async () => ({
    event: async () => undefined,
    span: async () => ({ end: async () => undefined }),
  }),
}));
vi.mock("../../supabase/functions/_shared/conversation-thread.ts", () => ({
  loadConversationThreadIds: async (_service: unknown, id: string) => [id],
}));
vi.mock("../../supabase/functions/_shared/chip-router.ts", () => ({
  routeReplyChip: async () => null,
  chipContinuityIdempotencyKey: () => "chip-continuity",
}));

function agentRow(): Row {
  return {
    id: AGENT_ID,
    user_id: "user-1",
    name: "Agente MobiMedical",
    status: "active",
    type: "receptive",
    prompt_compiled: "Você é a Eva, atendente virtual da MobiMedical no WhatsApp.",
    llm_provider: "openai",
    llm_model: "gpt-4o-mini",
    restrictions: null,
    transfer_number: null,
    transfer_trigger: "after_all_questions",
    agent_config: [{ qualification_questions: [], transfer_summary_template: null }],
    agent_clinic_config: [
      {
        enabled: true,
        pronto_atendimento_enabled: true,
        magic_link_enabled: true,
        scheduling_enabled: false,
        portal_url: "https://app.mobimedical.com.br",
      },
    ],
  };
}

function resolveQuery(q: { table: string; op: string; filters: Array<[string, unknown]> }) {
  const filter = (name: string) => q.filters.find(([field]) => field === name)?.[1];
  if (q.op !== "select") return { data: null, error: null };
  switch (q.table) {
    case "agent_message_jobs":
      return { data: m.job, error: null };
    case "agents":
      return { data: agentRow(), error: null };
    case "conversations":
      return { data: { ...m.conversation }, error: null };
    case "devices":
      return {
        data: { id: DEVICE_ID, instance_name: "chip01", provider: "uazapi", status: "connected" },
        error: null,
      };
    case "messages": {
      const id = filter("id");
      if (id) return { data: m.history.find((row) => row.id === id) ?? null, error: null };
      return { data: [...m.history].reverse(), error: null };
    }
    default:
      return { data: [], error: null };
  }
}

function chatSession(step: string): Record<string, unknown> {
  return {
    id: "s1",
    flow: "REGISTRATION",
    step,
    returnStep: null,
    status: "ACTIVE",
    invalidCount: 0,
    fullName: "Maria Souza",
    hasBirthDate: true,
    hasCpf: true,
    dependents: [],
    draftDependentName: null,
    consentAccepted: step.startsWith("PIN"),
    pinPending: false,
    registered: false,
    holderPhone: false,
    pinConfigured: false,
    authorized: false,
    pinLocked: false,
    otpVerified: false,
    planCode: null,
    checkoutStatus: null,
    paid: false,
  };
}

function fakeSupabase() {
  return {
    from(table: string) {
      const q = { table, op: "select", filters: [] as Array<[string, unknown]> };
      const builder: Record<string, unknown> = {};
      const chain = () => builder;
      Object.assign(builder, {
        select: chain,
        neq: chain,
        not: chain,
        in: chain,
        gt: chain,
        or: chain,
        order: chain,
        limit: chain,
        eq: (field: string, value: unknown) => {
          q.filters.push([field, value]);
          return builder;
        },
        update: () => {
          q.op = "update";
          return builder;
        },
        insert: async () => ({ data: null, error: null }),
        single: async () => resolveQuery(q),
        maybeSingle: async () => resolveQuery(q),
        then: (resolve: (value: unknown) => unknown, reject: (error: unknown) => unknown) =>
          Promise.resolve(resolveQuery(q)).then(resolve, reject),
      });
      return builder;
    },
    async rpc(name: string, args: Row) {
      switch (name) {
        case "eva_whatsapp_chat_session_load":
          return {
            data: m.chatEnabled
              ? { enabled: true, session: m.chatSession, phoneHasAccount: false }
              : { enabled: false },
            error: null,
          };
        case "eva_whatsapp_chat_unseal": {
          const value = m.sealed.get(args.p_message_id as string) ?? null;
          m.sealed.delete(args.p_message_id as string);
          return { data: value, error: null };
        }
        case "eva_whatsapp_chat_session_save": {
          const patch = args.p_patch as Record<string, unknown>;
          m.saves.push(patch);
          m.chatSession = { ...(m.chatSession ?? chatSession("ASK_NAME")) };
          if (typeof patch.step === "string") m.chatSession.step = patch.step;
          if (typeof patch.flow === "string") m.chatSession.flow = patch.flow;
          if (typeof patch.planCode === "string") m.chatSession.planCode = patch.planCode;
          return { data: { enabled: true, session: m.chatSession, cpfStatus: null }, error: null };
        }
        case "eva_whatsapp_chat_venda_pix":
          return { data: m.vendaPix, error: null };
        case "eva_receptive_text_continuous_delivery_required":
          return { data: false, error: null };
        case "eva_finance_mobimedical_prompt_context":
          return {
            data: [
              {
                id: "INDIVIDUAL",
                name: "Individual",
                amountCents: 3990,
                billingInterval: "monthly",
              },
            ],
            error: null,
          };
        case "eva_patient_first_access_whatsapp_issue":
          m.firstAccess(args);
          return { data: { outcome: "ISSUED", challengeId: "challenge-1" }, error: null };
        case "eva_llm_economy_context":
          return { data: m.economy, error: null };
        case "eva_llm_usage_record":
          return { data: null, error: null };
        case "eva_whatsapp_chat_otp_issue":
          return {
            data: {
              outcome: "ISSUED",
              code: "123456",
              destination: "+5511911112222",
              destinationHint: "2222",
            },
            error: null,
          };
        case "eva_phone_change_chat_start":
          return {
            data: {
              outcome: "ISSUED",
              code: "654321",
              destination: "+5511912345678",
              destinationHint: "5678",
            },
            error: null,
          };
        case "eva_whatsapp_consulta_state_get":
          return { data: m.consultaState, error: null };
        case "eva_whatsapp_consulta_scope":
          return {
            data: {
              outcome: "READY",
              empresaId: "e0000000-0000-4000-8000-000000000001",
              productId: "p1",
              clientId: "cl1",
              dependents: [],
            },
            error: null,
          };
        case "eva_whatsapp_dependente_vagas":
          m.vagasCalls += 1;
          return { data: { outcome: "FULL" }, error: null };
        case "eva_ad_lead_context":
        case "eva_venda_autonoma_context":
          return { data: null, error: null };
        case "eva_voice_reply_resolve":
          return { data: { enabled: false }, error: null };
        case "record_device_health":
          return { data: null, error: null };
        default:
          throw new Error(`unexpected rpc ${name}`);
      }
    },
  };
}

beforeAll(async () => {
  vi.stubGlobal("Deno", { env: { get: (key: string) => m.env[key] } });
  vi.stubGlobal(
    "fetch",
    vi.fn(async (url: string, init: { body: string }) => {
      if (String(url) !== "https://api.openai.com/v1/chat/completions")
        throw new Error(`NETWORK_FORBIDDEN ${String(url)}`);
      const body = JSON.parse(init.body) as LlmBody;
      m.llmBodies.push(body);
      const content = m.llmReplies.length ? (m.llmReplies.shift() as string) : m.llmReply;
      return Response.json({ choices: [{ message: { content } }] });
    }),
  );
  await import("../../supabase/functions/process-message/index.ts");
});
afterAll(() => vi.unstubAllGlobals());

beforeEach(() => {
  m.env = {
    AGENT_REPLIES_ENABLED: "true",
    OPENAI_API_KEY: "sk-test-only",
    EVA_PATIENT_FIRST_ACCESS_CHALLENGE_SECRET: "first-access-test-secret",
    EVA_PATIENT_AUTH_PEPPER: PEPPER,
  };
  m.history = [];
  m.conversation = {
    id: CONVERSATION_ID,
    empresa_id: "e0000000-0000-4000-8000-000000000001",
    contact_number: "5511988887777",
    contact_name: "Maria Souza",
    instance_name: "chip01",
    status: "active",
    agent_paused: false,
    device_id: DEVICE_ID,
    lead_data: {},
  };
  m.sent = [];
  m.sentTo = [];
  m.failTo = null;
  m.economy = null;
  m.llmReplies = [];
  m.llmBodies = [];
  m.llmReply = "";
  m.chatEnabled = true;
  m.chatSession = null;
  m.sealed.clear();
  m.saves = [];
  m.video.mockReset();
  m.video.mockImplementation(async ({ cpfConfirmation }: { cpfConfirmation?: string | null }) =>
    cpfConfirmation
      ? {
          status: "ACTIVE",
          sessionUrl: "https://sala.invalid/x",
          reused: false,
          externalEffects: true,
        }
      : { status: "NEED_CPF", externalEffects: false },
  );
  m.firstAccess.mockReset();
  m.consultaState = null;
  m.vagasCalls = 0;
  m.contexts = [];
  m.vendaPix = false;
});

let counter = 0;
/** The webhook stores the classified text and seals the value; then the job runs. */
async function turn(text: string, expectedStep: "CPF" | "PIN" | null, llmReply = "") {
  const id = `m${++counter}`;
  const classified = classifySensitiveInbound(text, expectedStep);
  m.history.push({ id, role: "user", content: classified.content });
  if (classified.sealed) m.sealed.set(id, classified.sealed);
  m.job = {
    conversation_id: CONVERSATION_ID,
    agent_id: AGENT_ID,
    device_id: DEVICE_ID,
    incoming_message_id: id,
  };
  m.llmReply = llmReply;
  const sentBefore = m.sent.length;
  const llmBefore = m.llmBodies.length;
  const response = await m.handler!(
    new Request("https://unit.invalid/process-message", {
      method: "POST",
      headers: { "x-eva-job-id": `job-${id}` },
    }),
  );
  expect(response.status).toBe(200);
  const sent = m.sent.slice(sentBefore);
  for (const message of sent)
    m.history.push({ id: `${id}-out`, role: "assistant", content: message });
  return { reply: sent.join("\n"), llm: m.llmBodies.slice(llmBefore), stored: classified.content };
}

describe("MobiMedical pelo WhatsApp na Edge process-message", () => {
  it("dúvida no meio do cadastro: a IA responde sem ver o CPF e o passo vem em seguida", async () => {
    m.chatSession = chatSession("ASK_CPF");
    const cpf = await turn("529.982.247-25", "CPF");
    expect(cpf.stored).toBe("[CPF recebido]");
    expect(cpf.llm).toHaveLength(0);
    expect(cpf.reply).toContain("dependentes");
    expect(m.saves.at(-1)).toMatchObject({ cpf: CPF_DIGITS, step: "ASK_DEPENDENTS" });

    const question = await turn(
      "quanto custa o plano?",
      null,
      "O Individual sai R$ 39,90 por mês.",
    );
    expect(question.llm).toHaveLength(1);
    const payload = JSON.stringify(question.llm[0]);
    expect(payload).not.toContain(CPF_DIGITS);
    expect(payload).not.toContain("529.982.247-25");
    expect(payload).toContain("[CPF recebido]");
    expect(question.reply).toContain("O Individual sai R$ 39,90 por mês.");
    expect(question.reply).toContain("Para continuar: Quer incluir dependentes");
    expect(JSON.stringify(m.history)).not.toContain(CPF_DIGITS);
  });

  it("passo do PIN: resposta sem IA, e só o segredo do portal (HMAC) vai ao banco", async () => {
    m.chatSession = chatSession("PIN_CREATE");
    const pin = await turn("4821", "PIN");
    expect(pin.stored).toBe("[PIN recebido]");
    expect(pin.llm).toHaveLength(0);
    expect(pin.reply).toContain("Digite o PIN de novo");
    const secret = createHmac("sha256", PEPPER)
      .update("eva:patient-auth:v1:account-pin:4821")
      .digest("hex");
    expect(m.saves.at(-1)).toMatchObject({ pinPendingSecret: secret, step: "PIN_CONFIRM" });
    expect(JSON.stringify(m.saves)).not.toContain('"4821"');
    expect(JSON.stringify(m.history)).not.toContain("4821");
  });

  it("pedido de cadastro: com a flag ligada o cadastro começa no chat (sem link do portal)", async () => {
    const start = await turn("quero contratar", null, "OPEN_EVA_PATIENT_REGISTRATION");
    expect(start.reply).toContain("Vamos fazer o seu cadastro na MobiMedical por aqui mesmo");
    expect(start.reply).toContain("Qual é o seu nome completo?");
    expect(m.firstAccess).not.toHaveBeenCalled();
    expect(m.saves.at(-1)).toMatchObject({ flow: "REGISTRATION", step: "ASK_NAME" });
  });

  it("flag desligada: o pedido de cadastro continua indo para o link do portal", async () => {
    m.chatEnabled = false;
    const start = await turn("quero contratar", null, "OPEN_EVA_PATIENT_REGISTRATION");
    expect(start.reply).toContain("/entrada-clinica?challenge=");
    expect(m.firstAccess).toHaveBeenCalledTimes(1);
    expect(m.saves).toHaveLength(0);
  });

  it("OPEN_PLAN_CHECKOUT com eva.venda_pix_chat desligada: ignorado, tirado do texto e sem efeito", async () => {
    const start = await turn("quero o familiar", null, "Perfeito!\nOPEN_PLAN_CHECKOUT:plan=FAMILY");
    expect(start.reply).toBe("Perfeito!");
    expect(start.reply).not.toContain("OPEN_PLAN_CHECKOUT");
    expect(JSON.stringify(start.llm)).not.toContain("CHECKOUT DE PLANO PELO CHAT (ATIVO)");
    expect(m.saves).toHaveLength(0);
    expect(m.firstAccess).not.toHaveBeenCalled();
  });

  it("OPEN_PLAN_CHECKOUT com a flag ligada: o cadastro guiado abre com o plano pré-escolhido", async () => {
    m.vendaPix = true;
    const start = await turn(
      "quero o familiar",
      null,
      "Ótima escolha, já gero seu PIX de R$ 1,00!\nOPEN_PLAN_CHECKOUT:plan=FAMILY",
    );
    expect(JSON.stringify(start.llm)).toContain("CHECKOUT DE PLANO PELO CHAT (ATIVO)");
    expect(start.reply).toContain("Qual é o seu nome completo?");
    expect(start.reply).toContain("confirmo o plano Familiar");
    // A prosa da IA (com valor inventado) não vai ao cliente; o marcador também não.
    expect(start.reply).not.toContain("R$ 1,00");
    expect(start.reply).not.toContain("OPEN_PLAN_CHECKOUT");
    expect(m.saves.at(-1)).toMatchObject({
      flow: "REGISTRATION",
      step: "ASK_NAME",
      planCode: "FAMILY",
    });
    expect(m.firstAccess).not.toHaveBeenCalled();
  });

  it("OPEN_PLAN_CHECKOUT com plano fora da tabela: recusado, cai no cadastro sem plano", async () => {
    m.vendaPix = true;
    const start = await turn("quero com desconto", null, "OPEN_PLAN_CHECKOUT:plan=PROMO_50");
    expect(start.reply).toContain("Qual é o seu nome completo?");
    expect(start.reply).not.toContain("OPEN_PLAN_CHECKOUT");
    expect(m.saves.some((patch) => "planCode" in patch)).toBe(false);
  });

  it("OPEN_PLAN_CHECKOUT com cadastro pelo chat desligado: nada acontece, mesmo com a flag", async () => {
    m.vendaPix = true;
    m.chatEnabled = false;
    const start = await turn(
      "quero o individual",
      null,
      "Claro!\nOPEN_PLAN_CHECKOUT:plan=INDIVIDUAL",
    );
    expect(start.reply).toBe("Claro!");
    expect(m.saves).toHaveLength(0);
  });

  it("CPF fora do cadastro (pronto atendimento): vai lacrado à videochamada, nunca à IA", async () => {
    const result = await turn(
      `meu cpf é ${CPF_DIGITS}, quero falar com médico agora`,
      null,
      "SEND_MAGIC_LINK",
    );
    expect(result.stored).not.toContain(CPF_DIGITS);
    for (const body of result.llm) expect(JSON.stringify(body)).not.toContain(CPF_DIGITS);
    expect(m.video).toHaveBeenCalledWith(expect.objectContaining({ cpfConfirmation: CPF_DIGITS }));
    expect(result.reply).toContain("https://sala.invalid/x");
  });

  it("troca de número: o código ao número novo vai pela faixa transacional (troca_numero), não como clinic_activation", async () => {
    m.chatSession = { ...chatSession("PHONE_CHANGE_NEW"), flow: "PHONE_CHANGE" };
    const result = await turn("11 91234-5678", null);
    expect(result.reply).toContain("654321");
    const code = m.contexts.find((c) => c.number.toString().includes("5678"));
    expect(code).toMatchObject({
      source: "clinic_activation",
      transactional: { reason: "troca_numero", origin: "sistema" },
    });
    // as demais respostas do chat não ganham faixa transacional
    const others = m.contexts.filter((c) => c !== code);
    for (const c of others) expect(c.transactional).toBeUndefined();
  });

  it("dependente pelo WhatsApp: o CPF lacrado chega ao passo DEP_DATA (não responde CPF inválido)", async () => {
    m.consultaState = { active: true, step: "DEP_DATA", data: { attempts: 0 } };
    const result = await turn(`cpf ${CPF_DIGITS} celular 11 98888-1234`, null);
    expect(result.reply).not.toContain("CPF válido");
    expect(result.reply).toContain("vagas de dependente ocupadas");
    expect(m.vagasCalls).toBe(1);
    expect(result.stored).not.toContain(CPF_DIGITS);
    for (const body of result.llm) expect(JSON.stringify(body)).not.toContain(CPF_DIGITS);
  });

  it("código pedido de outro número: se não puder ser enviado, a pessoa recebe aviso claro e o passo do PIN volta", async () => {
    m.chatSession = {
      ...chatSession("PIN_VERIFY"),
      flow: "PIN_VERIFY",
      returnStep: "PLAN_CONFIRM",
      registered: true,
      pinConfigured: true,
    };
    m.failTo = "11911112222";
    const result = await turn("CÓDIGO", "PIN");
    expect(result.llm).toHaveLength(0);
    expect(result.reply).toContain("Não consegui enviar o código para o WhatsApp cadastrado");
    expect(result.reply).toContain("ATENDENTE");
    expect(result.reply).not.toContain("123456");
    expect(m.sentTo).toEqual(["5511988887777"]);
    expect(m.saves.at(-1)).toMatchObject({
      flow: "PIN_VERIFY",
      step: "PIN_VERIFY",
      returnStep: "PLAN_CONFIRM",
    });
  });

  it("código pedido de outro número: enviado ao WhatsApp cadastrado, com aviso no chat atual", async () => {
    m.chatSession = {
      ...chatSession("PIN_VERIFY"),
      flow: "PIN_VERIFY",
      returnStep: "PLAN_CONFIRM",
      registered: true,
      pinConfigured: true,
    };
    const result = await turn("CÓDIGO", "PIN");
    expect(m.sentTo).toEqual(["+5511911112222", "5511988887777"]);
    expect(m.sent[0]).toContain("123456");
    expect(result.reply).toContain("Enviei um código de 6 números");
    expect(m.saves.at(-1)).toMatchObject({ step: "OTP_VERIFY" });
  });

  it("modelo de raciocínio com resposta curta: soma folga ao teto e, se vier vazio, tenta de novo sem teto curto", async () => {
    m.economy = { flags: { respostasCurtas: { max_output_tokens: 220 } } };
    m.llmReplies = ["", "Olá! Como posso ajudar?"];
    const result = await turn("oi", null);
    expect(result.reply).toContain("Olá! Como posso ajudar?");
    expect(m.llmBodies).toHaveLength(2);
    const [first, second] = m.llmBodies as unknown as Array<Record<string, unknown>>;
    expect(first.model).toBe("gpt-6-luna");
    expect(first.max_completion_tokens).toBe(220 + 1024);
    expect(second.max_completion_tokens).toBe(400 + 1024);
  });

  it("modelo de raciocínio vazio duas vezes: mensagem segura em vez de erro 500", async () => {
    m.economy = { flags: { respostasCurtas: { max_output_tokens: 220 } } };
    m.llmReplies = ["", ""];
    const result = await turn("oi", null);
    expect(m.llmBodies).toHaveLength(2);
    expect(result.reply).toContain("não consegui responder agora");
    expect(result.reply).toContain("ATENDENTE");
  });
});
