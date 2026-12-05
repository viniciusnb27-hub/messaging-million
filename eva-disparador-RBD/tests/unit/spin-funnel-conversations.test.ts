// Bateria de conversas simuladas do funil WhatsApp da MobiMedical (SPIN
// receptivo 6bffe308 no chip01). Roda a Edge process-message de verdade, com
// banco, WhatsApp, LSX e OpenAI falsos: a resposta do modelo vem de fixture.
// Várias fixtures erram de propósito (vendem plano a quem pediu pronto
// atendimento, esquecem o marcador) para provar que o roteamento do servidor
// segura o funil sem depender do modelo.
import { readFileSync } from "node:fs";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { renderFollowupTemplate } from "../../supabase/functions/_shared/followup-engine";
import { isConversationDisinterest } from "../../supabase/functions/_shared/optout";

type Handler = (request: Request) => Promise<Response>;
type Row = Record<string, unknown>;
type Message = { id: string; role: string; content: string; media_type?: string | null };
type LlmBody = { model: string; messages: Array<{ role: string; content: string }> };
type VideoArgs = { cpfConfirmation?: string | null };

const SPIN_ID = "6bffe308-48d7-45d6-84ab-883035fe3231";
const CONVERSATION_ID = "c0000000-0000-4000-8000-000000000001";
const DEVICE_ID = "d0000000-0000-4000-8000-000000000001";
const CPF = "123.456.789-09";
const CPF_DIGITS = "12345678909";

const m = vi.hoisted(() => ({
  handler: null as ((request: Request) => Promise<Response>) | null,
  env: {} as Record<string, string>,
  store: {
    history: [] as Array<{ id: string; role: string; content: string; media_type?: string | null }>,
    conversation: {} as Record<string, unknown>,
    clinic: {} as Record<string, unknown>,
    transferNumber: null as string | null,
    job: null as Record<string, unknown> | null,
    adLead: null as Record<string, unknown> | null,
    vendaAutonoma: null as Record<string, unknown> | null,
    plans: null as Array<Record<string, unknown>> | null,
  },
  sent: [] as Array<{ via: "text" | "audio"; text: string; source: string }>,
  llmBodies: [] as Array<{ model: string; messages: Array<{ role: string; content: string }> }>,
  llmReply: (() => "") as (body: { messages: Array<{ role: string; content: string }> }) => string,
  video: vi.fn(),
  optout: vi.fn(),
  handoff: vi.fn(),
  firstAccess: vi.fn(),
  logs: [] as Array<{ event: string; data: Record<string, unknown> }>,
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
  logEvent: (event: string, data: Record<string, unknown>) => m.logs.push({ event, data }),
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
  deliverTextMessage: async (context: { source: string }, _number: string, text: string) => {
    m.sent.push({ via: "text", text, source: context.source });
    return { ok: true, raw: {} };
  },
  deliverMediaMessage: async () => ({ ok: true, raw: {} }),
  deliverEphemeralAudioMessage: async (
    context: { source: string },
    _number: string,
    _audio: string,
    text: string,
  ) => {
    m.sent.push({ via: "audio", text, source: context.source });
    return { ok: true, raw: {} };
  },
}));

vi.mock("../../supabase/functions/_shared/elevenlabs-tts.ts", () => ({
  generateSpeechWithElevenLabs: async () => ({
    status: "succeeded",
    audioDataUrl: "data:audio/mpeg;base64,AAAA",
    byteLength: 3,
    modelId: "voice-model",
    outputFormat: "mp3_44100_64",
  }),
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
  IN_EVA_HANDOFF_MESSAGE:
    "Perfeito! Vou passar sua conversa para uma pessoa da nossa equipe, que continua com você por aqui mesmo, neste número.",
  createCrmLeadForTransfer: async () => undefined,
  handoffConversationInsideEva: async (
    _service: unknown,
    conversationId: string,
    close: () => Promise<void>,
  ) => {
    m.handoff(conversationId);
    await close();
    m.store.conversation.status = "transferred";
    return { ok: true };
  },
}));

vi.mock("../../supabase/functions/_shared/campaignReply.ts", () => ({
  hasCampaignReplyContext: async () => false,
}));
vi.mock("../../supabase/functions/_shared/blacklist.ts", () => ({
  readBlacklistRows: async () => ({ data: [] }),
}));
vi.mock("../../supabase/functions/_shared/optout.ts", async (original) => ({
  ...(await original<object>()),
  persistInboundOptout: (...args: unknown[]) => m.optout(...args),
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

// Prompt do SPIN gravado em produção (scripts/eden-v2/sql/20261022-spin-receptivo-chip01.sql
// com a migration 20261024200200), resumido aos trechos que mudam o rumo da conversa.
const SPIN_PROMPT = [
  "PROMPT SPIN RECEPTIVO MOBIMEDICAL (dono, 22/10/2026)",
  "Você é a Eva, atendente virtual da MobiMedical (telemedicina 24 horas) no WhatsApp.",
  "- Familiar + 1 pessoa: R$ 108,90 (4 pessoas). Familiar + 2 pessoas: R$ 127,90 (5 pessoas).",
  "- Família com 6 pessoas ou mais: explique que um consultor monta o plano e emita TRANSFER_LEAD.",
  "- A partir de 5 vidas: quem fecha é um consultor; emita TRANSFER_LEAD.",
  "- Se a pessoa disser que não quer mais contato, agradeça, respeite e emita END_CONVERSATION.",
].join("\n");

const PLANS = [
  { id: "INDIVIDUAL", name: "Individual", amountCents: 3990, billingInterval: "monthly" },
  { id: "FAMILY", name: "Familiar", amountCents: 8990, billingInterval: "monthly" },
  {
    id: "FAMILY_PLUS_2",
    name: "Familiar + 2 pessoas",
    amountCents: 12790,
    billingInterval: "monthly",
  },
  { id: "COMPANY_1", name: "Empresa (por vida)", amountCents: 3990, billingInterval: "monthly" },
];

function agentRow(): Row {
  return {
    id: SPIN_ID,
    user_id: "user-1",
    name: "Agente IA 2 - Vendas SPIN",
    status: "active",
    type: "receptive",
    prompt_compiled: SPIN_PROMPT,
    llm_provider: "openai",
    llm_model: "gpt-4o-mini",
    restrictions: null,
    transfer_number: m.store.transferNumber,
    transfer_trigger: "after_all_questions",
    agent_config: [{ qualification_questions: [], transfer_summary_template: null }],
    agent_clinic_config: [m.store.clinic],
  };
}

function resolveQuery(q: {
  table: string;
  op: "select" | "update" | "insert";
  filters: Array<[string, unknown]>;
  payload: Row | null;
}) {
  const filter = (name: string) => q.filters.find(([field]) => field === name)?.[1];
  if (q.op === "update") {
    if (q.table === "conversations") Object.assign(m.store.conversation, q.payload);
    if (q.table === "messages") {
      const row = m.store.history.find((message) => message.id === filter("id"));
      if (row && typeof q.payload?.content === "string") row.content = q.payload.content;
    }
    return { data: null, error: null };
  }
  if (q.op === "insert") return { data: null, error: null };
  switch (q.table) {
    case "agent_message_jobs":
      return { data: m.store.job, error: null };
    case "agents":
      return { data: agentRow(), error: null };
    case "conversations":
      return { data: { ...m.store.conversation }, error: null };
    case "devices":
      return {
        data: { id: DEVICE_ID, instance_name: "chip01", provider: "uazapi", status: "connected" },
        error: null,
      };
    case "messages": {
      const id = filter("id");
      if (id)
        return { data: m.store.history.find((message) => message.id === id) ?? null, error: null };
      return {
        data: [...m.store.history].reverse().map(({ id: rowId, role, content }) => ({
          id: rowId,
          role,
          content,
        })),
        error: null,
      };
    }
    default:
      return { data: [], error: null };
  }
}

function fakeSupabase() {
  return {
    from(table: string) {
      const q = {
        table,
        op: "select" as "select" | "update" | "insert",
        filters: [] as Array<[string, unknown]>,
        payload: null as Row | null,
      };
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
        update: (payload: Row) => {
          q.op = "update";
          q.payload = payload;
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
        case "eva_receptive_text_continuous_delivery_required":
          return { data: false, error: null };
        case "eva_finance_mobimedical_prompt_context":
          return { data: m.store.plans ?? PLANS, error: null };
        case "record_device_health":
          return { data: null, error: null };
        case "eva_patient_first_access_whatsapp_issue":
          m.firstAccess(args);
          return { data: { outcome: "ISSUED", challengeId: "challenge-1" }, error: null };
        case "eva_voice_reply_resolve":
          return {
            data: {
              enabled: true,
              voiceId: "voice",
              modelId: "voice-model",
              outputFormat: "mp3_44100_64",
              maxTextChars: 600,
            },
            error: null,
          };
        case "eva_voice_economy_settings_read":
          return { data: {}, error: null };
        case "eva_voice_library_ready_list":
          return { data: [], error: null };
        case "eva_voice_economy_gate":
          return { data: { allowed: true, maxChars: 600, promote: false }, error: null };
        case "eva_voice_economy_record":
          return { data: true, error: null };
        case "eva_ad_lead_context":
          return { data: m.store.adLead, error: null };
        case "eva_whatsapp_chat_session_load":
          // Chat pelo WhatsApp (C1) desligado: a venda segue pelo link do portal.
          return { data: { enabled: false }, error: null };
        case "eva_venda_autonoma_context":
          return { data: m.store.vendaAutonoma, error: null };
        case "eva_record_inbound_optout":
          return { data: { recorded: true }, error: null };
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
      return Response.json({ choices: [{ message: { content: m.llmReply(body) } }] });
    }),
  );
  await import("../../supabase/functions/process-message/index.ts");
  // O import frio carrega todo o grafo da Edge (centenas de módulos). Com a máquina disputada
  // (CI, validação em paralelo) passa dos 10 s padrão do hook e derruba o arquivo inteiro.
}, 120_000);
afterAll(() => vi.unstubAllGlobals());

beforeEach(() => {
  m.env = {
    AGENT_REPLIES_ENABLED: "true",
    OPENAI_API_KEY: "sk-test-only",
    EVA_PATIENT_FIRST_ACCESS_CHALLENGE_SECRET: "first-access-test-secret",
  };
  m.store.history = [];
  m.store.transferNumber = null;
  m.store.adLead = null;
  m.store.vendaAutonoma = null;
  m.store.plans = null;
  m.store.conversation = {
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
  m.store.clinic = {
    enabled: true,
    pronto_atendimento_enabled: true,
    magic_link_enabled: true,
    scheduling_enabled: false,
    portal_url: "https://app.mobimedical.com.br",
  };
  m.sent = [];
  m.llmBodies = [];
  m.logs = [];
  m.video.mockReset();
  m.video.mockImplementation(async ({ cpfConfirmation }: VideoArgs) =>
    cpfConfirmation
      ? {
          status: "ACTIVE",
          sessionUrl: "https://portal.mobimedical.com.br/sala/abc",
          reused: false,
          externalEffects: true,
        }
      : { status: "NEED_CPF", externalEffects: false },
  );
  m.optout.mockReset();
  m.handoff.mockReset();
  m.firstAccess.mockReset();
});

let turnCounter = 0;
/** Um turno: o cliente escreve, a Edge roda e devolve o que saiu no WhatsApp. */
async function turn(
  text: string,
  llm: string | ((body: LlmBody) => string),
  options: { audio?: boolean } = {},
) {
  const id = `m${++turnCounter}`;
  m.store.history.push({
    id,
    role: "user",
    content: options.audio ? `[Áudio transcrito] ${text}` : text,
    media_type: options.audio ? "audio" : null,
  });
  m.store.job = {
    conversation_id: CONVERSATION_ID,
    agent_id: SPIN_ID,
    device_id: DEVICE_ID,
    incoming_message_id: id,
  };
  m.llmReply = typeof llm === "string" ? () => llm : llm;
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
    m.store.history.push({ id: `${id}-out`, role: "assistant", content: message.text });
  const llm0 = m.llmBodies[llmBefore];
  const routed = m.logs.filter((log) => log.event === "receptive_turn_routed").at(-1);
  return {
    sent,
    reply: sent.map((message) => message.text).join("\n"),
    systemPrompt: llm0?.messages[0]?.content ?? null,
    llmPayload: llm0 ? JSON.stringify(llm0) : null,
    intent: llm0 ? (routed?.data.intent as string | undefined) : undefined,
    adLeadStage: llm0 ? (routed?.data.ad_lead_stage as string | null | undefined) : undefined,
  };
}

const PORTAL_LINK = /https:\/\/app.mobimedical.com.br\/entrada-clinica\?challenge=challenge-1\./;
const questionCount = (text: string) => (text.match(/\?/g) ?? []).length;

describe("funil SPIN MobiMedical: conversas simuladas", () => {
  it("1. 'Oi' frio: apresenta a Eva e faz uma só pergunta de situação", async () => {
    const r = await turn(
      "Oi",
      "Oi, Maria! Eu sou a Eva, da MobiMedical: médico 24 horas pelo celular. O atendimento seria só para você, sua família ou sua empresa?",
    );
    expect(r.intent).toBe("greeting");
    expect(r.systemPrompt).toContain("PRIMEIRO CONTATO");
    expect(r.systemPrompt).toContain("Faça uma única pergunta");
    expect(questionCount(r.reply)).toBe(1);
    expect(m.video).not.toHaveBeenCalled();
  });

  it("2. pergunta de preço: responde com a lista autorizada e convida para a consulta grátis", async () => {
    const r = await turn(
      "Quanto custa?",
      "O Individual sai R$ 39,90 por mês e a primeira consulta é grátis. Seria para quantas pessoas?",
    );
    expect(r.intent).toBe("price");
    expect(r.systemPrompt).toContain("PERGUNTA DE PREÇO");
    expect(r.systemPrompt).toContain("PLANOS MOBIMEDICAL AUTORIZADOS");
    expect(questionCount(r.reply)).toBe(1);
  });

  it("3. família de 5: fecha no portal, sem consultor, e o 'pode mandar' recebe o link", async () => {
    const first = await turn(
      "Somos 5 pessoas, eu, meu marido e 3 filhos",
      "Para 5 pessoas o plano é o Familiar + 2 pessoas, R$ 127,90 por mês, e a primeira consulta é grátis. Posso te mandar o link do portal?",
    );
    expect(first.intent).toBe("sizing");
    expect(first.systemPrompt).toContain("Não transfira para consultor");
    expect(m.handoff).not.toHaveBeenCalled();
    expect(m.store.conversation.lead_data).toMatchObject({ tipo_cliente: "pf", vidas: "5" });

    // A fixture erra: em vez do marcador, o modelo pede dados pelo WhatsApp.
    const second = await turn("Pode mandar", "Ótimo! Qual é o seu nome completo e CPF?");
    expect(second.intent).toBe("buy_now");
    expect(second.reply).toMatch(PORTAL_LINK);
    expect(second.reply).not.toContain("CPF?");
    expect(m.firstAccess).toHaveBeenCalledTimes(1);
  });

  it("4. família de 3 e de 4 continuam no portal", async () => {
    for (const [text, vidas] of [
      ["É pra mim, minha esposa e meu filho, 3 pessoas", "3"],
      ["somos em quatro na família", "4"],
    ] as const) {
      m.store.conversation.lead_data = {};
      const r = await turn(text, "O Familiar cobre vocês. Quer fazer a primeira consulta grátis?");
      expect(r.intent).toBe("sizing");
      expect(m.store.conversation.lead_data).toMatchObject({ vidas });
    }
    expect(m.handoff).not.toHaveBeenCalled();
  });

  it("5. empresa de 1 a 4 vidas: vende no portal, sem transferir", async () => {
    const r = await turn(
      "Tenho uma empresa com 3 funcionários",
      "Para 3 vidas o Plano Empresa sai R$ 39,90 por vida, contratado no portal. Quer começar pela consulta grátis?",
    );
    expect(r.intent).toBe("sizing");
    expect(r.systemPrompt).toContain("EMPRESA COM 3 VIDAS");
    expect(m.handoff).not.toHaveBeenCalled();
    expect(m.store.conversation.lead_data).toMatchObject({ tipo_cliente: "empresa", vidas: "3" });
  });

  it("6. empresa com 5+ vidas: vai ao consultor mesmo se o modelo esquecer TRANSFER_LEAD", async () => {
    const r = await turn(
      "Quero para minha empresa, somos 12 funcionários",
      "Para 12 vidas fica R$ 478,80 por mês. Posso mandar o link?",
    );
    expect(r.intent).toBe("large_account");
    expect(m.handoff).toHaveBeenCalledWith(CONVERSATION_ID);
    expect(r.reply).toContain("pessoa da nossa equipe");
    expect(r.reply).not.toContain("478,80");
    expect(m.store.conversation.lead_data).toMatchObject({ tipo_cliente: "empresa", vidas: "12" });
  });

  it("6b. empresa em dois turnos ('é para a empresa' → 'quantas vidas?' → '8')", async () => {
    await turn("É para a minha empresa", "Legal! Quantas vidas seriam no total?");
    expect(m.handoff).not.toHaveBeenCalled();
    const r = await turn("8", "Para 8 vidas o valor é R$ 319,20.");
    expect(r.intent).toBe("large_account");
    expect(m.handoff).toHaveBeenCalledTimes(1);
  });

  it("7. pronto atendimento de quem já é paciente: CPF e videochamada, sem oferta de plano (#739)", async () => {
    // Fixture com o erro de 24/10: o SPIN oferecia plano a quem pediu P.A.
    const first = await turn(
      "Preciso de pronto atendimento",
      "Claro! Para quem você gostaria de contratar o plano?",
    );
    expect(first.intent).toBe("care_now");
    expect(first.systemPrompt).toContain("Não ofereça plano");
    expect(first.reply).toContain("confirme o CPF cadastrado");
    expect(first.reply).not.toContain("contratar o plano");

    // O modelo agradece e esquece o marcador: o servidor emite mesmo assim.
    const second = await turn(CPF, "Obrigada! Só um instante.");
    expect(second.intent).toBe("care_cpf");
    expect(m.video).toHaveBeenLastCalledWith(
      expect.objectContaining({ cpfConfirmation: CPF_DIGITS }),
    );
    expect(second.reply).toContain("https://portal.mobimedical.com.br/sala/abc");
    // O CPF nunca vai ao modelo.
    expect(second.llmPayload).not.toContain(CPF_DIGITS);
    expect(second.llmPayload).not.toContain(CPF);
  });

  it("8. pronto atendimento de quem não é paciente: recebe o link do portal com a consulta grátis", async () => {
    await turn("quero falar com um médico agora", "SEND_MAGIC_LINK");
    const r = await turn(
      "Não tenho cadastro ainda",
      "Sem problema! Temos o Individual por R$ 39,90. Para quantas pessoas seria?",
    );
    expect(r.intent).toBe("no_registration");
    expect(r.reply).toMatch(PORTAL_LINK);
    expect(r.reply).toContain("primeira consulta grátis");
    expect(r.reply).not.toContain("R$ 39,90");
  });

  it("8b. CPF que não confere (não paciente): link do portal em vez de beco sem saída", async () => {
    m.video.mockImplementation(async ({ cpfConfirmation }: VideoArgs) =>
      cpfConfirmation
        ? { status: "DENIED", externalEffects: false }
        : { status: "NEED_CPF", externalEffects: false },
    );
    await turn("Preciso de uma consulta agora", "SEND_MAGIC_LINK");
    const r = await turn(`meu cpf ${CPF}`, "SEND_MAGIC_LINK");
    expect(r.reply).toContain("Não consegui liberar a videochamada por aqui");
    expect(r.reply).toMatch(PORTAL_LINK);
    expect(r.reply).not.toContain(CPF_DIGITS);
  });

  it("8c. P.A. com magic link desligado: link do portal, nunca a oferta", async () => {
    m.store.clinic.magic_link_enabled = false;
    const r = await turn(
      "to passando mal, preciso de um médico",
      "Temos planos a partir de R$ 39,90!",
    );
    expect(r.intent).toBe("care_now");
    expect(r.reply).toMatch(PORTAL_LINK);
    expect(m.video).not.toHaveBeenCalled();
  });

  it("9. 'o plano tem pronto atendimento?' é pergunta de produto, não pedido de P.A.", async () => {
    const r = await turn(
      "O plano tem pronto atendimento? Quanto custa?",
      "Tem sim: médico 24 horas por vídeo. O Individual sai R$ 39,90 por mês. É só para você?",
    );
    expect(r.intent).not.toBe("care_now");
    expect(r.systemPrompt).not.toContain("PEDIDO DE PRONTO ATENDIMENTO");
    expect(m.video).not.toHaveBeenCalled();
    expect(r.reply).toContain("R$ 39,90");
  });

  it("10. sintoma grave: SAMU, sem venda e sem CPF", async () => {
    const r = await turn(
      "Meu filho está com falta de ar",
      "Ligue agora para o SAMU (192) ou vá ao pronto-socorro mais próximo.",
    );
    expect(r.intent).toBe("emergency");
    expect(r.systemPrompt).toContain("SAMU (192)");
    expect(m.video).not.toHaveBeenCalled();
    expect(r.reply).toContain("192");
  });

  it("11. objeções ficam com a Eva (sem encerrar) e voltam para a consulta grátis", async () => {
    for (const objection of ["Achei caro", "Vou pensar", "Já tenho convênio"]) {
      const r = await turn(
        objection,
        "Entendo! A primeira consulta é grátis e não tem taxa de adesão. Quer experimentar pelo link do portal?",
      );
      expect(r.intent).toBe("objection");
      expect(r.systemPrompt).toContain("Nunca ofereça desconto");
      expect(questionCount(r.reply)).toBe(1);
    }
    expect(m.optout).not.toHaveBeenCalled();
    expect(m.store.conversation.status).toBe("active");
  });

  it("12. opt-out e recusa seca encerram sem chamar o modelo nem responder", async () => {
    for (const text of ["Sair", "para de me mandar mensagem", "Não tenho interesse"]) {
      Object.assign(m.store.conversation, { status: "active", agent_paused: false });
      const r = await turn(text, "NÃO DEVERIA SER CHAMADO");
      expect(r.sent).toHaveLength(0);
      expect(r.llmPayload).toBeNull();
      expect(m.store.conversation.status).toBe("closed");
    }
    expect(m.optout).toHaveBeenCalledTimes(3);
  });

  it("13. pedido de pessoa: transfere mesmo sem o marcador do modelo", async () => {
    const r = await turn("Quero falar com um atendente", "Posso te ajudar por aqui mesmo!");
    expect(r.intent).toBe("human");
    expect(m.handoff).toHaveBeenCalledTimes(1);
  });

  it("14. áudio: a fala transcrita segue o mesmo roteamento e a resposta curta sai em áudio", async () => {
    const r = await turn(
      "quanto custa o plano pra família de três pessoas",
      "O Familiar cobre 3 pessoas por R$ 89,90 por mês. Quer fazer a consulta grátis?",
      { audio: true },
    );
    expect(r.intent).toBe("sizing");
    expect(r.systemPrompt).toContain("ESTILO DA RESPOSTA FALADA");
    expect(r.llmPayload).not.toContain("[Áudio transcrito]");
    expect(r.sent).toEqual([expect.objectContaining({ via: "audio" })]);
  });

  it("14b. áudio pedindo o link: o link sai em texto (áudio não leva link)", async () => {
    const r = await turn("quero contratar, me manda o link", "OPEN_EVA_PATIENT_REGISTRATION", {
      audio: true,
    });
    expect(r.intent).toBe("buy_now");
    expect(r.sent).toEqual([expect.objectContaining({ via: "text" })]);
    expect(r.reply).toMatch(PORTAL_LINK);
  });

  it("15. CPF enviado sem pedido: não vai ao modelo, não é confirmado e vira link do portal", async () => {
    const r = await turn(
      `Oi, meu CPF é ${CPF}, queria saber dos planos`,
      "Recebi seu CPF, seu cadastro está ok! Qual plano você quer?",
    );
    expect(r.intent).toBe("cpf_unsolicited");
    expect(r.llmPayload).not.toContain(CPF_DIGITS);
    expect(r.reply).not.toContain(CPF_DIGITS);
    expect(r.reply).not.toContain("cadastro está ok");
    expect(r.reply).toMatch(PORTAL_LINK);
    expect(m.video).not.toHaveBeenCalled();
  });

  it("16. o link do portal fica sozinho na linha (sem ponto colado)", async () => {
    const r = await turn("quero contratar", "OPEN_EVA_PATIENT_REGISTRATION");
    const linkLine = r.reply.split("\n").find((line) => line.includes("/entrada-clinica"));
    expect(linkLine).toMatch(/^https:\/\/\S+$/);
  });
});

// Lead de anúncio ou landing page (flag eva.ad_lead_approach): a primeira mensagem sai por
// template (motor de follow-up) e as respostas seguem o roteiro curto de _shared/ad-lead-script.ts
// sobre este mesmo funil. Os textos vêm da migration, como em produção.
const AD_MIGRATION = readFileSync(
  "supabase/migrations/20261026270000_eva_lead_frio_abertura.sql",
  "utf8",
);
const adTemplate = (kind: string, step: number) => {
  const row = new RegExp(`\\(null, '${kind}', ${step}, '((?:[^']|'')+)'\\)`).exec(AD_MIGRATION);
  if (!row) throw new Error(`template ${kind}:${step} not found`);
  return row[1].replace(/''/g, "'");
};
const AD_VARS = {
  nome: " Maria",
  campanha: "Consulta grátis MobiMedical",
  oferta: "sua consulta grátis",
};
const adLead = (extra: Record<string, unknown> = {}) => ({
  source: "meta_ads",
  campaign: AD_VARS.campanha,
  offer: AD_VARS.oferta,
  variant: 2,
  status: "PENDING",
  client_status: null,
  trial_used: false,
  ...extra,
});
/** A abertura (variação sorteada) já saiu pelo motor de follow-up antes do primeiro turno. */
const openWith = (variant: number) => {
  m.store.adLead = adLead({ variant });
  m.store.history.push({
    id: `opener-${variant}`,
    role: "assistant",
    content: renderFollowupTemplate(adTemplate("ad_lead_opener", variant), AD_VARS),
  });
};

describe("lead de anúncio: conversas simuladas", () => {
  it("as três variações abrem com nome, campanha e oferta, e convidam para o link", () => {
    for (const variant of [1, 2, 3]) {
      const text = renderFollowupTemplate(adTemplate("ad_lead_opener", variant), AD_VARS);
      expect(text).toMatch(/^Oi Maria\b/);
      expect(text).toContain(AD_VARS.campanha);
      expect(text).toContain(AD_VARS.oferta);
      expect(text).toContain("link");
      expect(text.trim().endsWith("?") || text.includes("Ainda tem interesse?")).toBe(true);
    }
    expect(renderFollowupTemplate(adTemplate("ad_lead_opener", 1), {})).toMatch(/^Oi, vi que/);
  });

  it("1. lead que responde: confirma o interesse e o 'sim' recebe o link do portal", async () => {
    openWith(2);
    const first = await turn(
      "Oi",
      "Oi, Maria! A primeira consulta é grátis, por vídeo e sem compromisso. Posso te mandar o link do portal?",
    );
    expect(first.adLeadStage).toBe("confirm_interest");
    expect(first.systemPrompt).toContain("LEAD DE ANÚNCIO");
    expect(first.systemPrompt).toContain(AD_VARS.campanha);
    expect(first.systemPrompt).not.toContain("PRIMEIRO CONTATO");
    expect(questionCount(first.reply)).toBe(1);
    const routed = m.logs.filter((log) => log.event === "receptive_turn_routed").at(-1);
    expect(routed?.data.ad_lead_variant).toBe(2);

    // A fixture erra: pede dados em vez do marcador. O servidor manda o link.
    const second = await turn("Sim, pode mandar", "Ótimo! Me passa seu nome completo e CPF?");
    expect(second.intent).toBe("buy_now");
    expect(second.reply).toMatch(PORTAL_LINK);
    expect(second.reply).not.toContain("CPF?");
  });

  it("1b. 'sim' direto na abertura: link na hora, em qualquer variação", async () => {
    for (const variant of [1, 2, 3]) {
      m.store.history = [];
      openWith(variant);
      const r = await turn("sim", "OPEN_EVA_PATIENT_REGISTRATION");
      expect(r.intent).toBe("buy_now");
      expect(r.reply).toMatch(PORTAL_LINK);
    }
  });

  it("1c. dúvida no meio do roteiro: responde curto e volta para a consulta grátis", async () => {
    openWith(1);
    await turn("Oi", "A primeira consulta é grátis. Posso mandar o link?");
    const r = await turn(
      "Quanto custa depois?",
      "Depois o Individual sai R$ 39,90 por mês, mas a primeira é grátis. Quer o link?",
    );
    expect(r.intent).toBe("price");
    expect(r.adLeadStage).toBe("offer_trial");
    expect(r.systemPrompt).toContain("Não faça o questionário completo");
  });

  it("2. lead que some: 15 min, 2 h e 24 h por template, e o último lembra o SAIR", () => {
    expect(AD_MIGRATION).toContain(
      "ad_lead_steps_minutes integer[] not null default '{15,120,1440}'",
    );
    const steps = [1, 2, 3].map((step) =>
      renderFollowupTemplate(adTemplate("ad_lead_no_reply", step), AD_VARS),
    );
    for (const text of steps) {
      expect(text).toMatch(/^Oi Maria\b/);
      expect(text).toContain("grátis");
      expect(isConversationDisinterest(text)).toBe(false);
    }
    expect(steps[2]).toContain("SAIR");
  });

  it("2b. quem volta depois do follow-up de 24 h com 'quero' recebe o link", async () => {
    openWith(3);
    m.store.history.push({
      id: "fu-3",
      role: "assistant",
      content: renderFollowupTemplate(adTemplate("ad_lead_no_reply", 3), AD_VARS),
    });
    const r = await turn("quero", "OPEN_EVA_PATIENT_REGISTRATION");
    expect(r.intent).toBe("buy_now");
    expect(r.reply).toMatch(PORTAL_LINK);
  });

  it("3. lead que quer falar com humano: transfere, mesmo vindo de anúncio", async () => {
    openWith(1);
    const r = await turn("Quero falar com uma pessoa", "Posso te ajudar por aqui!");
    expect(r.intent).toBe("human");
    expect(m.handoff).toHaveBeenCalledTimes(1);
  });

  it("4. lead que já é cliente: sem oferta de degustação nem de plano", async () => {
    openWith(2);
    m.store.adLead = adLead({ client_status: "PAGANTE" });
    const r = await turn(
      "Oi, eu já tenho o plano",
      "Que bom ter você com a gente! Em que posso ajudar?",
    );
    expect(r.adLeadStage).toBe("client");
    expect(r.systemPrompt).toContain("Ela já é cliente");
    expect(r.systemPrompt).toContain("Não ofereça consulta grátis nem plano");
    expect(r.reply).not.toMatch(PORTAL_LINK);
  });

  it("4b. cliente que pede médico agora vai ao pronto atendimento, não à venda", async () => {
    openWith(2);
    m.store.adLead = adLead({ client_status: "PAGANTE" });
    const r = await turn("Preciso de pronto atendimento", "Quer conhecer o plano?");
    expect(r.intent).toBe("care_now");
    expect(r.adLeadStage).toBe("client");
    expect(r.reply).toContain("confirme o CPF cadastrado");
  });

  it("5. opt-out: encerra sem modelo e sem resposta", async () => {
    for (const text of ["Sair", "para de me mandar mensagem", "Não tenho interesse"]) {
      m.store.history = [];
      openWith(1);
      Object.assign(m.store.conversation, { status: "active", agent_paused: false });
      const r = await turn(text, "NÃO DEVERIA SER CHAMADO");
      expect(r.sent).toHaveLength(0);
      expect(r.llmPayload).toBeNull();
      expect(m.store.conversation.status).toBe("closed");
    }
    expect(m.optout).toHaveBeenCalledTimes(3);
  });

  it("6. depois da primeira consulta: oferta do plano e link para assinar", async () => {
    openWith(2);
    m.store.adLead = adLead({ trial_used: true });
    m.store.history.push({
      id: "plan-offer",
      role: "assistant",
      content: renderFollowupTemplate(adTemplate("ad_lead_plan_offer", 1), AD_VARS),
    });
    const r = await turn(
      "Foi ótima, gostei muito do médico",
      "Que bom! O Individual sai R$ 39,90 por mês, com médico 24 horas. Posso te mandar o link para assinar?",
    );
    expect(r.adLeadStage).toBe("plan_offer");
    expect(r.systemPrompt).toContain("Ela já fez a primeira consulta grátis");
    const accept = await turn("pode mandar", "OPEN_EVA_PATIENT_REGISTRATION");
    expect(accept.intent).toBe("buy_now");
    expect(accept.reply).toMatch(PORTAL_LINK);
  });

  it("6b. degustação que acabou sem pagamento (OPORTUNIDADE): volta a ser abordada com o plano", async () => {
    openWith(1);
    m.store.adLead = adLead({ variant: 1, client_status: "OPORTUNIDADE" });
    const r = await turn(
      "Oi",
      "Oi, Maria! Quer continuar com médico 24 horas? O Individual sai R$ 39,90 por mês. Posso mandar o link?",
    );
    expect(r.adLeadStage).toBe("plan_offer");
    expect(r.systemPrompt).not.toContain("Ela já é cliente");
  });

  it("7. flag desligada: o mesmo 'Oi' segue o SPIN de sempre", async () => {
    const r = await turn(
      "Oi",
      "Oi! Eu sou a Eva, da MobiMedical. Seria para você, sua família ou sua empresa?",
    );
    expect(r.adLeadStage).toBeNull();
    expect(r.intent).toBe("greeting");
    expect(r.systemPrompt).not.toContain("LEAD DE ANÚNCIO");
  });
});

// Escala S3 (flag eva.venda_autonoma_mei): a mesma Edge, com o contexto de venda ligado, vende
// sozinha para MEI e pessoa física. Tabela oficial no formato da produção (nomes P.A.).
const OFFICIAL_PLANS = [
  { id: "1", name: "Empresa 1 vida", amountCents: 3990, billingInterval: "monthly" },
  { id: "2", name: "Empresa 2 vidas", amountCents: 7980, billingInterval: "monthly" },
  { id: "3", name: "Empresa 3 vidas", amountCents: 11970, billingInterval: "monthly" },
  { id: "4", name: "Empresa 4 vidas", amountCents: 15960, billingInterval: "monthly" },
  { id: "5", name: "P.A. Individual", amountCents: 3990, billingInterval: "monthly" },
  { id: "6", name: "P.A. Duplo", amountCents: 5990, billingInterval: "monthly" },
  {
    id: "7",
    name: "P.A. Familiar 89,90 - titular + 2 dependentes",
    amountCents: 8990,
    billingInterval: "monthly",
  },
  {
    id: "9",
    name: "P.A. Familiar + 2 pessoas (5 vidas)",
    amountCents: 12790,
    billingInterval: "monthly",
  },
];
const VENDA_CTX = {
  enabled: true,
  client_status: null,
  trial_used: false,
  portal_link_sent: false,
  pending_payment: false,
  hours_since_previous_user: null,
  consultation_prices: [
    {
      rule: "ESPECIALISTA",
      label: "Consulta com especialista",
      nonSubscriberCents: 14990,
      subscriberCents: 9990,
    },
    {
      rule: "PSICOLOGIA_NUTRICAO",
      label: "Psicologia e Nutrição",
      nonSubscriberCents: 7500,
      subscriberCents: 4990,
    },
  ],
};
const DISPARO_MEI =
  "Oi! Aqui é a Eva, da MobiMedical. Para MEI: médico por vídeo 24 horas pelo celular, e a primeira consulta é grátis. Posso te contar como funciona?";
const AI_OFFER =
  "Entendo! A MobiMedical complementa o que você já tem, com médico por vídeo na hora. Posso te mandar o link do portal para a primeira consulta grátis?";
const vendaStage = (from: number) =>
  m.logs
    .slice(from)
    .filter((log) => log.event === "venda_autonoma_turn")
    .at(-1)?.data.stage;

type VendaResult = { name: string; closed: boolean; human: boolean; optout: boolean };
const vendaResults: VendaResult[] = [];
const vendaTranscript: string[] = [];

describe("venda autônoma MEI/PF (flag eva.venda_autonoma_mei): conversas simuladas na Edge", () => {
  const start = (ctx: Record<string, unknown> = {}) => {
    m.store.plans = OFFICIAL_PLANS;
    m.store.vendaAutonoma = { ...VENDA_CTX, ...ctx };
    m.store.history.push({ id: "disparo", role: "assistant", content: DISPARO_MEI });
  };
  const say = async (text: string, llm = AI_OFFER) => {
    const llmBefore = m.llmBodies.length;
    const logsBefore = m.logs.length;
    const r = await turn(text, llm);
    const usedAi = m.llmBodies.length > llmBefore;
    const stage = vendaStage(logsBefore) ?? "descadastro";
    vendaTranscript.push(
      `- Cliente: ${text}\n  Eva [${stage}${usedAi ? ", IA simulada" : ", pronta"}]: ${r.reply.replace(/\n/g, " ") || "(sem resposta)"}`,
    );
    return { ...r, usedAi };
  };
  const finish = (name: string, last: { reply: string }) => {
    const human = m.handoff.mock.calls.length > 0;
    const optout = m.optout.mock.calls.length > 0;
    const result = { name, closed: PORTAL_LINK.test(last.reply) && !human, human, optout };
    vendaResults.push(result);
    const label = result.closed
      ? "FECHOU SOZINHA (link do portal)"
      : human
        ? "CONSULTOR"
        : optout
          ? "SAIR"
          : "aberta";
    vendaTranscript.push(`=> ${label}\n`);
    return result;
  };
  const title = (name: string) => vendaTranscript.push(`### ${name}`);

  it("1. aceita de primeira: 'sim' ao disparo recebe o link, sem IA", async () => {
    title("1. Aceita de primeira");
    start();
    const r = await say("sim");
    expect(r.usedAi).toBe(false);
    expect(finish("1. Aceita", r).closed).toBe(true);
  });

  it("2. pergunta preço: tabela oficial sem IA, 'só pra mim' e link", async () => {
    title("2. Pergunta preço");
    start();
    const a = await say("Quanto custa?");
    expect(a.usedAi).toBe(false);
    expect(a.reply).toContain("R$ 39,90");
    const b = await say("só pra mim");
    expect(b.reply).toContain("Individual");
    expect(m.store.conversation.lead_data).toMatchObject({ tipo_cliente: "pf", vidas: "1" });
    const c = await say("pode mandar");
    expect(finish("2. Preço", c).closed).toBe(true);
  });

  it("3. objeção de preço: resposta aprovada com a tabela única, nunca desconto", async () => {
    title("3. Objeção de preço");
    start();
    const a = await say("oi");
    expect(a.reply).toContain("primeira consulta é grátis");
    const b = await say("achei caro");
    expect(b.usedAi).toBe(true);
    expect(b.systemPrompt).toContain("Objeção de preço");
    expect(b.systemPrompt).toContain("R$ 149,90 avulsa");
    expect(b.systemPrompt).toContain("Nunca peça CPF");
    const c = await say("pode mandar o link");
    expect(finish("3. Objeção de preço", c).closed).toBe(true);
  });

  it("4. já tenho plano: complementa e volta para a consulta grátis", async () => {
    title("4. Já tenho plano");
    start();
    const a = await say("já tenho plano de saúde");
    expect(a.systemPrompt).toContain("já tem plano de saúde");
    const b = await say("pode mandar");
    expect(finish("4. Já tenho plano", b).closed).toBe(true);
  });

  it("5. família de 3: pergunta quantas, preço do Familiar e link", async () => {
    title("5. Família 3 vidas");
    start();
    await say("oi");
    const a = await say("minha família");
    expect(a.reply).toContain("Quantas pessoas");
    const b = await say("3");
    expect(b.reply).toContain("R$ 89,90");
    expect(m.store.conversation.lead_data).toMatchObject({ vidas: "3" });
    const c = await say("sim");
    expect(m.handoff).not.toHaveBeenCalled();
    expect(finish("5. Família 3", c).closed).toBe(true);
  });

  it("6. empresa com 6 vidas vai ao consultor mesmo se a IA esquecer o marcador", async () => {
    title("6. Empresa 6 vidas");
    start();
    const r = await say(
      "tenho uma empresa com 6 funcionários",
      "Que legal! Posso te mandar o link do portal?",
    );
    expect(m.handoff).toHaveBeenCalledTimes(1);
    expect(r.reply).not.toMatch(PORTAL_LINK);
    expect(finish("6. Empresa 6", r).human).toBe(true);
  });

  it("7. SAIR: descadastra, sem IA e sem resposta", async () => {
    title("7. SAIR");
    start();
    await say("oi");
    const r = await say("SAIR");
    expect(r.usedAi).toBe(false);
    expect(m.optout).toHaveBeenCalled();
    expect(finish("7. SAIR", r).optout).toBe(true);
  });

  it("8. some e volta: retomada pronta e link novo", async () => {
    title("8. Some e volta");
    start();
    await say("oi");
    m.store.vendaAutonoma = { ...VENDA_CTX, hours_since_previous_user: 40 };
    const a = await say("oi");
    expect(a.reply).toContain("Que bom que você voltou");
    const b = await say("sim");
    expect(finish("8. Some e volta", b).closed).toBe(true);
  });

  it("9. paga: depois do pagamento é cliente e não recebe mais oferta", async () => {
    title("9. Paga");
    start();
    const a = await say("quero a consulta grátis");
    expect(a.reply).toMatch(PORTAL_LINK);
    finish("9. Paga", a);
    m.store.vendaAutonoma = { ...VENDA_CTX, client_status: "PAGANTE", portal_link_sent: true };
    const b = await say(
      "obrigada, já paguei",
      "Que bom! Seu plano está ativo; quando precisar de médico é só pedir aqui.",
    );
    expect(b.systemPrompt).toContain("JÁ É CLIENTE");
    expect(b.reply).not.toMatch(PORTAL_LINK);
    vendaTranscript.push("=> cliente ativo; as boas-vindas saem pelo toque venda_welcome\n");
  });

  it("10. não paga: cobrança aberta lembrada e link para concluir no Financeiro", async () => {
    title("10. Não paga");
    start();
    await say("quero contratar");
    m.store.vendaAutonoma = {
      ...VENDA_CTX,
      pending_payment: true,
      portal_link_sent: true,
      hours_since_previous_user: 26,
    };
    const a = await say("oi");
    expect(a.reply).toContain("aba Financeiro");
    const b = await say("sim");
    expect(b.reply).toContain("conclui o pagamento");
    expect(b.reply).not.toContain("primeira consulta grátis");
    expect(finish("10. Não paga", b).closed).toBe(true);
  });

  it("11. MEI pergunta como funciona: abertura com dor e benefício, depois link", async () => {
    title("11. MEI pergunta como funciona");
    start();
    const a = await say(
      "sou MEI, como funciona?",
      "Funciona assim: você fala com um médico por vídeo em minutos, 24 horas, sem perder o dia de trabalho. A primeira consulta é grátis. É só para você?",
    );
    expect(a.systemPrompt).toContain("ABERTURA");
    expect(a.systemPrompt).toContain("R$ 39,90");
    const b = await say("pode mandar o link");
    expect(finish("11. MEI", b).closed).toBe(true);
  });

  it("12. fez a consulta grátis e não assinou: oferta do plano e link para assinar", async () => {
    title("12. Fez a consulta grátis e não assinou");
    start({ trial_used: true, client_status: "DEGUSTACAO" });
    const a = await say("oi");
    expect(a.reply).toContain("R$ 39,90");
    expect(a.reply).not.toContain("consulta grátis");
    const b = await say("sim");
    expect(b.reply).toContain("escolhe o seu plano");
    expect(finish("12. Consulta grátis feita", b).closed).toBe(true);
  });

  it("13. às 2h da manhã: o cliente chama e a Eva vende do mesmo jeito (sem janela)", async () => {
    title("13. Cliente chama às 2h da manhã");
    // 02:00 em São Paulo (05:00 UTC). A janela de 8h às 20h só vale para mensagens que a Eva inicia.
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(new Date("2026-10-27T05:00:00.000Z"));
    try {
      start();
      const a = await say("oi, ainda dá pra contratar agora?");
      expect(a.reply.length).toBeGreaterThan(0);
      const b = await say("quanto custa?");
      expect(b.reply).toContain("R$ 39,90");
      const c = await say("pode mandar o link");
      expect(c.reply).toMatch(PORTAL_LINK);
      expect(finish("13. Às 2h", c).closed).toBe(true);
    } finally {
      vi.useRealTimers();
    }
  });

  it("14. B2B: empresa pequena, argumento NR-1, sem plano familiar, preço por vida e link", async () => {
    title("14. B2B: empresa com 3 pessoas");
    start();
    const a = await say("tenho uma empresa");
    expect(a.usedAi).toBe(false);
    expect(a.reply).toContain("colaboradores");
    expect(a.reply).toContain("NR-1");
    expect(a.reply).not.toMatch(/famíli/i);
    const b = await say("3");
    expect(b.reply).toContain("Empresa 3 vidas");
    expect(b.reply).not.toMatch(/Familiar|Individual/);
    expect(m.store.conversation.lead_data).toMatchObject({ tipo_cliente: "empresa", vidas: "3" });
    const c = await say("pode mandar");
    expect(m.handoff).not.toHaveBeenCalled();
    expect(finish("14. B2B 3 vidas", c).closed).toBe(true);
  });

  it("15. B2B pergunta da NR-1: 'em breve', sem preço de NR-1, e fecha a telemedicina", async () => {
    title("15. B2B: pergunta da NR-1");
    start();
    const a = await say("minha empresa precisa se adequar à NR-1, vocês têm?");
    expect(a.usedAi).toBe(false);
    expect(a.reply).toContain("em breve");
    expect(a.reply).not.toMatch(/R\$/);
    const b = await say("somos 4 funcionários");
    expect(b.reply).toContain("Empresa 4 vidas");
    const c = await say("sim");
    expect(finish("15. B2B NR-1", c).closed).toBe(true);
  });

  it("16. B2B com 8 colaboradores: vai ao vendedor, mesmo falando de NR-1", async () => {
    title("16. B2B: 8 colaboradores");
    start();
    const r = await say(
      "tenho 8 colaboradores e quero ver essa NR-1",
      "Ótimo! Posso te mandar o link do portal?",
    );
    expect(m.handoff).toHaveBeenCalledTimes(1);
    expect(r.reply).not.toMatch(PORTAL_LINK);
    expect(finish("16. B2B 8 vidas", r).human).toBe(true);
  });

  it("17. B2B pergunta preço: valor por vida da tabela, nunca o Familiar", async () => {
    title("17. B2B: pergunta preço");
    start();
    const a = await say("quanto custa para minha empresa?");
    expect(a.usedAi).toBe(false);
    expect(a.reply).toContain("por vida");
    expect(a.reply).not.toMatch(/Familiar|Individual/);
    const b = await say("2");
    expect(b.reply).toContain("Empresa 2 vidas");
    const c = await say("pode mandar o link");
    expect(finish("17. B2B preço", c).closed).toBe(true);
  });

  it("flag desligada: o mesmo 'Quanto custa?' segue o SPIN de sempre (IA)", async () => {
    m.store.plans = OFFICIAL_PLANS;
    m.store.vendaAutonoma = null;
    const llmBefore = m.llmBodies.length;
    await turn("Quanto custa?", "O Individual sai R$ 39,90. Para quantas pessoas?");
    expect(m.llmBodies.length).toBe(llmBefore + 1);
    expect(m.logs.some((log) => log.event === "venda_autonoma_turn")).toBe(false);
  });

  it("taxa: todos os roteiros vendáveis fecham sozinhos", () => {
    const sellable = vendaResults.filter((r) => !r.human && !r.optout);
    const closed = sellable.filter((r) => r.closed);
    if (process.env.VENDA_TRANSCRIPT === "1")
      console.log(
        `${vendaTranscript.join("\n")}\nTAXA: ${closed.length}/${sellable.length} roteiros vendáveis fecharam sozinhos`,
      );
    expect(sellable.length).toBe(14);
    expect(closed.length).toBe(sellable.length);
  });
});
