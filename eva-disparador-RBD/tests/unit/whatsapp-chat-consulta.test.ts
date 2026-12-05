// Consulta completa pelo WhatsApp (C2 v2): vídeo, dependente, degustação e especialista com PIX,
// com um mundo falso que segue o contrato das RPCs e Edges do portal.
import { beforeEach, describe, expect, it, vi } from "vitest";
import { runConsultaTurn } from "../../supabase/functions/_shared/whatsapp-chat-consulta";
import type {
  ChatDeps,
  ChatSessionView,
  ChatTurnResult,
} from "../../supabase/functions/_shared/whatsapp-chat-registration";

const CONV = "c0000000-0000-4000-8000-0000000000c2";
const EMPRESA = "e0000000-0000-4000-8000-000000000001";
const PRODUCT = "b0000000-0000-4000-8000-000000000001";
const HOLDER = "a0000000-0000-4000-8000-000000000001";
const KID = "a0000000-0000-4000-8000-000000000002";
const REQUEST = "d0000000-0000-4000-8000-000000000009";

type Edge = { fn: string; body: Record<string, unknown> };

function world(
  overrides: { authorized?: boolean; registered?: boolean; dependents?: boolean } = {},
) {
  const w = {
    state: null as null | {
      step: string;
      beneficiary: string | null;
      requestId: string | null;
      data: Record<string, unknown>;
    },
    edges: [] as Edge[],
    rpcs: [] as string[],
    events: [] as string[],
    saves: [] as Record<string, unknown>[],
    authorized: overrides.authorized ?? true,
    registered: overrides.registered ?? true,
    dependents: overrides.dependents ?? false,
    paidPrepare: { error: null as unknown, data: { syncId: "s1", status: "READY" } as unknown },
    trialPrepare: { error: { code: "403" } as unknown, data: null as unknown },
    emergency: {
      status: 200,
      body: { ok: true, status: "ACTIVE", sessionUrl: "https://video.test/s/1" } as unknown,
    },
    consultationPaid: false,
    commitStatus: "CONFIRMED",
    quote: {
      enabled: true,
      quoted: true,
      amountCents: 9990,
      payable: true,
      subscriber: true,
    } as Record<string, unknown>,
    checkout: {
      status: 200,
      body: {
        status: "CREATED",
        paymentUrl: "https://pay.test/p/1",
        pix: { copyPaste: "000201PIX" },
      } as unknown,
    },
  };
  const session = (): ChatSessionView =>
    ({
      id: "s",
      flow: "MENU",
      step: "MENU",
      returnStep: null,
      status: "ACTIVE",
      invalidCount: 0,
      registered: w.registered,
      authorized: w.authorized,
      pinLocked: false,
    }) as unknown as ChatSessionView;
  const deps: ChatDeps = {
    rpc: async (fn, args) => {
      w.rpcs.push(fn);
      switch (fn) {
        case "eva_whatsapp_chat_session_save":
          w.saves.push(args.p_patch as Record<string, unknown>);
          return { data: { enabled: true, session: session() }, error: null };
        case "eva_whatsapp_consulta_scope":
          return {
            data: w.authorized
              ? {
                  outcome: "READY",
                  empresaId: EMPRESA,
                  productId: PRODUCT,
                  clientId: HOLDER,
                  dependents: w.dependents ? [{ clientId: KID, firstName: "Ana" }] : [],
                }
              : { outcome: "NOT_AUTHORIZED" },
            error: null,
          };
        case "eva_whatsapp_consulta_state_get":
          return {
            data: w.state
              ? {
                  active: true,
                  step: w.state.step,
                  beneficiaryClientId: w.state.beneficiary,
                  requestId: w.state.requestId,
                  data: w.state.data,
                }
              : { active: false },
            error: null,
          };
        case "eva_whatsapp_consulta_state_set":
          w.state = {
            step: args.p_step as string,
            beneficiary: (args.p_beneficiary as string | null) ?? null,
            requestId: (args.p_request_id as string | null) ?? null,
            data: (args.p_data as Record<string, unknown>) ?? {},
          };
          return { data: true, error: null };
        case "eva_whatsapp_consulta_state_clear":
          w.state = null;
          return { data: true, error: null };
        case "eva_whatsapp_consulta_event":
          w.events.push(args.p_event as string);
          return { data: true, error: null };
        case "eva_whatsapp_chat_native_context":
          return {
            data: {
              outcome: "READY",
              userId: "u1",
              phone: "+5511999990000",
              credentialVersion: 1,
              needsCredential: false,
            },
            error: null,
          };
        case "eva_whatsapp_chat_device_open":
          return { data: { outcome: "OPEN" }, error: null };
        default:
          return { data: true, error: null };
      }
    },
    pinSecret: async () => null,
    createPatientUser: async () => null,
    rebindPatientUser: async () => false,
    setNativeCredential: async () => true,
    signInNative: async () => ({
      accessToken: "t",
      sessionId: "sid",
      signOut: async () => undefined,
    }),
    callPortalEdge: async (fn, body) => {
      w.edges.push({ fn, body });
      if (fn === "eva-clinic-emergency-session") return w.emergency;
      if (fn === "eva-clinic-catalog") {
        const result =
          body.action === "specialties"
            ? [
                { id: 11, name: "Dermatologia" },
                { id: 12, name: "Psicologia" },
              ]
            : body.action === "business_days"
              ? ["2026-10-30", "2026-11-03"]
              : ["09:00", "10:30"];
        return { status: 200, body: { ok: true, result } };
      }
      if (fn === "eva-clinic-appointment")
        return body.action === "recheck"
          ? { status: 200, body: { ok: true, status: "AVAILABILITY_CONFIRMED" } }
          : { status: 200, body: { ok: true, status: w.commitStatus } };
      if (fn === "eva-patient-plan-checkout") return w.checkout;
      return { status: 404, body: null };
    },
    callPortalRpc: async (fn) => {
      if (fn === "eva_patient_clinic_paid_prepare") return w.paidPrepare as never;
      if (fn === "eva_patient_clinic_trial_prepare") return w.trialPrepare as never;
      if (fn === "eva_clinic_appointment_request")
        return { data: { request: { id: REQUEST } }, error: null };
      if (fn === "eva_clinic_paid_consultation_context")
        return {
          data: {
            ...w.quote,
            consultation: w.consultationPaid
              ? { status: "PAID" }
              : { status: "AWAITING_PAYMENT", paymentUrl: "https://pay.test/p/1" },
          },
          error: null,
        };
      return { data: null, error: { code: "404" } };
    },
    sha256Hex: async (value) => `${value.length.toString(16).padStart(8, "0")}`.repeat(8),
    randomHex: (bytes) => "ab".repeat(bytes),
    links: { terms: "https://t", privacy: "https://p", portal: "https://portal.test" },
    log: vi.fn(),
  };
  return { w, deps };
}

const texts = (result: ChatTurnResult | null) =>
  result && result.kind === "reply" ? result.messages.map((m) => m.text).join("\n") : "";

async function say(deps: ChatDeps, text: string) {
  return runConsultaTurn(deps, { conversationId: CONV, text });
}

describe("consulta pelo WhatsApp: vídeo (pronto atendimento)", () => {
  let ctx: ReturnType<typeof world>;
  beforeEach(() => {
    ctx = world();
  });

  it("plano pago: prepara o acesso e envia o link da vídeo, na mesma ordem do portal", async () => {
    const out = await say(ctx.deps, "quero uma consulta");
    expect(texts(out)).toContain("https://video.test/s/1");
    const edge = ctx.w.edges.find((e) => e.fn === "eva-clinic-emergency-session");
    expect(edge?.body).toMatchObject({
      financial_provisioning_id: "s1",
      beneficiary_client_id: HOLDER,
    });
    expect(ctx.w.events).toContain("whatsapp.consulta.video_enviada");
    expect(ctx.w.state).toBeNull();
  });

  it("degustação logo após o cadastro: sem plano pago, usa o teste grátis do portal", async () => {
    ctx.w.paidPrepare = { error: { code: "403" }, data: null };
    ctx.w.trialPrepare = { error: null, data: { trialId: "t1", status: "READY" } };
    const out = await say(ctx.deps, "quero uma consulta");
    expect(texts(out)).toContain("https://video.test/s/1");
    expect(ctx.w.edges.find((e) => e.fn === "eva-clinic-emergency-session")?.body).toMatchObject({
      trial_provisioning_id: "t1",
    });
  });

  it("sem cobertura: oferece especialista ou plano e não envia link", async () => {
    ctx.w.paidPrepare = { error: { code: "403" }, data: null };
    ctx.w.emergency = { status: 409, body: { error: { code: "clinic_benefit_unavailable" } } };
    const out = await say(ctx.deps, "quero uma consulta");
    expect(texts(out)).not.toContain("https://");
    expect(texts(out)).toContain("ESPECIALISTA");
    expect(ctx.w.events).toContain("whatsapp.consulta.sem_cobertura");
  });

  it("às 3h da manhã responde na hora: nada no fluxo olha o relógio", async () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-10-27T06:00:00Z"));
    try {
      expect(texts(await say(ctx.deps, "quero uma consulta"))).toContain("https://video.test/s/1");
    } finally {
      vi.useRealTimers();
    }
  });

  it("sem conta com este celular não responde (segue a venda e o cadastro)", async () => {
    ctx = world({ registered: false });
    expect(await say(ctx.deps, "quero uma consulta")).toBeNull();
    expect(ctx.w.edges).toHaveLength(0);
  });

  it("outro número: pede PIN ou código antes de qualquer link", async () => {
    ctx = world({ authorized: false });
    const out = await say(ctx.deps, "quero uma consulta");
    expect(texts(out)).toContain("PIN");
    expect(ctx.w.saves.some((s) => s.flow === "PIN_VERIFY" && s.returnStep === "CONSULTA")).toBe(
      true,
    );
    expect(ctx.w.edges).toHaveLength(0);
    expect(ctx.w.state?.step).toBe("AFTER_PIN");
  });

  it("não muda nada quando a mensagem não é consulta", async () => {
    expect(await say(ctx.deps, "bom dia")).toBeNull();
  });
});

describe("consulta pelo WhatsApp: titular pedindo para dependente", () => {
  it("pergunta para quem é e abre o vídeo no escopo do dependente", async () => {
    const { w, deps } = world({ dependents: true });
    const ask = await say(deps, "quero uma consulta");
    expect(texts(ask)).toContain("1. Para mim");
    expect(texts(ask)).toContain("2. Ana");
    const out = await say(deps, "2");
    expect(texts(out)).toContain("https://video.test/s/1");
    expect(texts(out)).toContain("Ana");
    const edge = w.edges.find((e) => e.fn === "eva-clinic-emergency-session");
    expect(edge?.body.beneficiary_client_id).toBe(KID);
    expect(edge?.body.financial_provisioning_id).toBeUndefined();
    expect(w.events).toContain("whatsapp.consulta.dependente");
  });

  it("resposta fora da lista repete a pergunta", async () => {
    const { deps } = world({ dependents: true });
    await say(deps, "quero uma consulta");
    expect(texts(await say(deps, "9"))).toContain("Responda com o número");
  });
});

describe("consulta pelo WhatsApp: especialista com PIX", () => {
  it("especialidade, dia, horário, preço de assinante, PIX e confirmação depois de pago", async () => {
    const { w, deps } = world();
    const list = await say(deps, "quero marcar com um especialista");
    expect(texts(list)).toContain("Dermatologia");
    const days = await say(deps, "1");
    expect(texts(days)).toContain("30/10");
    const times = await say(deps, "1");
    expect(texts(times)).toContain("09:00");
    const quote = await say(deps, "2");
    expect(texts(quote)).toContain("R$ 99,90");
    expect(texts(quote)).toContain("assinante");
    const pix = await say(deps, "sim");
    expect(texts(pix)).toContain("https://pay.test/p/1");
    expect(texts(pix)).toContain("000201PIX");
    expect(w.edges.find((e) => e.fn === "eva-patient-plan-checkout")?.body).toMatchObject({
      consultation_request_id: REQUEST,
      expected_cents: 9990,
    });
    // Ainda não pagou: não confirma na LSX.
    expect(texts(await say(deps, "paguei"))).toContain("Ainda não recebi");
    expect(
      w.edges.some((e) => e.fn === "eva-clinic-appointment" && e.body.action === "commit"),
    ).toBe(false);
    w.consultationPaid = true;
    const done = await say(deps, "paguei");
    expect(texts(done)).toContain("consulta marcada");
    expect(
      w.edges.some((e) => e.fn === "eva-clinic-appointment" && e.body.action === "commit"),
    ).toBe(true);
    expect(w.events).toEqual(
      expect.arrayContaining([
        "whatsapp.consulta.especialista_pix",
        "whatsapp.consulta.especialista_confirmada",
      ]),
    );
    expect(w.state).toBeNull();
  });

  it("sem plano ativo não gera PIX e oferece o plano", async () => {
    const { w, deps } = world();
    w.quote = {
      enabled: true,
      quoted: true,
      amountCents: 14990,
      payable: false,
      subscriber: false,
    };
    await say(deps, "quero agendar com especialista");
    await say(deps, "1");
    await say(deps, "1");
    const out = await say(deps, "1");
    expect(texts(out)).toContain("plano ativo");
    expect(w.edges.some((e) => e.fn === "eva-patient-plan-checkout")).toBe(false);
  });

  it("sessão coberta pelo pacote: sem PIX, confirma com SIM", async () => {
    const { w, deps } = world();
    w.quote = { enabled: true, quoted: true, credit: true, amountCents: 0, payable: false };
    w.consultationPaid = true;
    await say(deps, "quero marcar com um especialista");
    await say(deps, "1");
    await say(deps, "1");
    const quote = await say(deps, "1");
    expect(texts(quote)).toContain("1 crédito do seu pacote");
    expect(texts(quote)).not.toContain("plano ativo");
    expect(texts(await say(deps, "talvez"))).toContain("1 crédito do seu pacote");
    const done = await say(deps, "sim");
    expect(texts(done)).toContain("Sessão marcada");
    expect(texts(done)).not.toContain("Pagamento");
    expect(w.edges.some((e) => e.fn === "eva-patient-plan-checkout")).toBe(false);
    expect(
      w.edges.some((e) => e.fn === "eva-clinic-appointment" && e.body.action === "commit"),
    ).toBe(true);
  });

  it("sessão do pacote recusada: não fala em pagamento nem em devolver valor", async () => {
    const { w, deps } = world();
    w.quote = { enabled: true, quoted: true, credit: true, amountCents: 0, payable: false };
    w.consultationPaid = true;
    w.commitStatus = "REJECTED";
    await say(deps, "quero marcar com um especialista");
    await say(deps, "1");
    await say(deps, "1");
    await say(deps, "1");
    const out = texts(await say(deps, "sim"));
    expect(out).toContain("crédito segue no saldo");
    expect(out).not.toContain("devolver o valor");
    expect(out).not.toContain("Recebi o pagamento");
  });

  it("flag da consulta paga desligada: não promete a consulta", async () => {
    const { w, deps } = world();
    w.quote = { enabled: false };
    await say(deps, "quero agendar com especialista");
    await say(deps, "1");
    await say(deps, "1");
    expect(texts(await say(deps, "1"))).toContain("ainda não está liberada");
  });

  it("cancelar em qualquer passo limpa o estado", async () => {
    const { w, deps } = world();
    await say(deps, "quero agendar com especialista");
    expect(texts(await say(deps, "cancelar"))).toContain("cancelei");
    expect(w.state).toBeNull();
  });

  it("LINK repete o mesmo PIX (mesma chave de idempotência)", async () => {
    const { w, deps } = world();
    await say(deps, "quero agendar com especialista");
    await say(deps, "1");
    await say(deps, "1");
    await say(deps, "1");
    await say(deps, "sim");
    await say(deps, "link");
    const keys = w.edges
      .filter((e) => e.fn === "eva-patient-plan-checkout")
      .map((e) => e.body.idempotency_key);
    expect(keys).toHaveLength(2);
    expect(keys[0]).toBe(keys[1]);
  });
});
