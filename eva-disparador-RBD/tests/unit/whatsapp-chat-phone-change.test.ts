// Troca de número pelo WhatsApp cadastrado (20261031232930, flag eva.troca_numero_otp_duplo)
// e o texto do "esqueci o PIN" (E3). Banco falso que segue o contrato das RPCs; a regra de
// verdade está no SQL e no pgTAP eva_troca_numero_otp_duplo.
import { beforeEach, describe, expect, it } from "vitest";
import {
  CODE_DELIVERY_FAILED,
  CODE_DELIVERY_FAILED_FORGOT_PIN,
  expectedSensitiveKind,
  isPhoneChange,
  runWhatsAppChatTurn,
  type ChatDeps,
  type ChatSessionView,
  type ChatTurnResult,
} from "../../supabase/functions/_shared/whatsapp-chat-registration";

const CONVERSATION = "c0000000-0000-4000-8000-0000000000c9";

function baseSession(): ChatSessionView {
  return {
    id: "s1",
    flow: "MENU",
    step: "MENU",
    returnStep: null,
    status: "ACTIVE",
    invalidCount: 0,
    fullName: "Maria Silva",
    hasBirthDate: false,
    hasCpf: false,
    dependents: [],
    draftDependentName: null,
    consentAccepted: true,
    pinPending: false,
    registered: true,
    holderPhone: true,
    pinConfigured: true,
    authorized: true,
    pinLocked: false,
    otpVerified: false,
    planCode: null,
    checkoutStatus: null,
    paid: false,
  };
}

function world() {
  const w = {
    flag: true,
    recent: false,
    session: baseSession() as ChatSessionView | null,
    pinOk: false,
    sealed: null as { kind: string; value: string } | null,
    starts: [] as string[],
    code: "482913",
    calls: [] as string[],
    otpIssue: {
      outcome: "ISSUED",
      code: "111222",
      destination: "+5511999990001",
      destinationHint: "0001",
    } as Record<string, unknown>,
  };
  const deps: ChatDeps = {
    rpc: async (fn, args) => {
      w.calls.push(fn);
      switch (fn) {
        case "eva_whatsapp_chat_session_load":
          return {
            data: { enabled: true, session: w.session, phoneHasAccount: true },
            error: null,
          };
        case "eva_whatsapp_chat_unseal": {
          const value = w.sealed;
          w.sealed = null;
          return { data: value, error: null };
        }
        case "eva_whatsapp_chat_session_save": {
          const patch = args.p_patch as Record<string, unknown>;
          if (!w.session) w.session = { ...baseSession(), flow: "MENU", step: "MENU" };
          if (typeof patch.flow === "string") w.session.flow = patch.flow;
          if (typeof patch.step === "string") w.session.step = patch.step;
          if (typeof patch.invalidCount === "number") w.session.invalidCount = patch.invalidCount;
          return { data: { session: w.session }, error: null };
        }
        case "eva_whatsapp_chat_pin_verify":
          w.pinOk = args.p_pin_secret === "secret-1234";
          return {
            data: w.pinOk ? { outcome: "OK" } : { outcome: "WRONG", remaining: 4 },
            error: null,
          };
        case "eva_phone_change_chat_start": {
          const phone = String(args.p_new_phone);
          w.starts.push(phone);
          if (!w.flag) return { data: { outcome: "DISABLED" }, error: null };
          if (w.recent) return { data: { outcome: "PIN_RECENT" }, error: null };
          if (!w.pinOk) return { data: { outcome: "PIN_REQUIRED" }, error: null };
          if (!phone) return { data: { outcome: "PHONE_INVALID" }, error: null };
          if (phone.endsWith("0000000")) return { data: { outcome: "PHONE_IN_USE" }, error: null };
          return {
            data: {
              outcome: "ISSUED",
              code: w.code,
              destination: `+55${phone.replace(/^55/, "")}`,
              destinationHint: phone.slice(-4),
            },
            error: null,
          };
        }
        case "eva_phone_change_chat_verify":
          return args.p_code === w.code
            ? {
                data: {
                  outcome: "OK",
                  oldHint: "0211",
                  newHint: "4321",
                  destination: "+5511987654321",
                },
                error: null,
              }
            : { data: { outcome: "WRONG" }, error: null };
        case "eva_whatsapp_chat_otp_issue":
          return { data: w.otpIssue, error: null };
        default:
          return { data: null, error: { code: "unexpected" } };
      }
    },
    pinSecret: async (pin) => (pin === "1234" ? "secret-1234" : "secret-other"),
    createPatientUser: async () => null,
    rebindPatientUser: async () => false,
    setNativeCredential: async () => false,
    signInNative: async () => null,
    callPortalEdge: async () => ({ status: 500, body: null }),
    callPortalRpc: async () => ({ data: null, error: { code: "x" } }),
    sha256Hex: async (value) => value,
    randomHex: () => "00",
    links: { terms: "https://t", privacy: "https://p", portal: "https://app.mobimedical.com.br" },
    log: () => undefined,
  };
  const turn = (text: string, sealed: { kind: string; value: string } | null = null) => {
    w.sealed = sealed;
    return runWhatsAppChatTurn(deps, { conversationId: CONVERSATION, messageId: "m", text });
  };
  return { w, turn };
}

const texts = (result: ChatTurnResult) =>
  result.kind === "reply" ? result.messages.map((m) => m.text) : [];

describe("troca de número pelo WhatsApp cadastrado", () => {
  let ctx: ReturnType<typeof world>;
  beforeEach(() => {
    ctx = world();
  });

  it("reconhece o pedido e sela PIN e código nos passos novos", () => {
    expect(isPhoneChange("quero trocar meu numero")).toBe(true);
    expect(isPhoneChange("mudar o celular")).toBe(true);
    expect(isPhoneChange("meu whatsapp novo")).toBe(true);
    expect(isPhoneChange("trocar o pin")).toBe(false);
    expect(expectedSensitiveKind("PHONE_CHANGE_PIN")).toBe("PIN");
    expect(expectedSensitiveKind("PHONE_CHANGE_OTP")).toBe("OTP");
    expect(expectedSensitiveKind("PHONE_CHANGE_NEW")).toBeNull();
  });

  it("flag desligada: segue como hoje (a IA responde) e nada é criado", async () => {
    ctx.w.flag = false;
    const result = await ctx.turn("Quero trocar meu número");
    expect(result.kind).toBe("pass");
    expect(ctx.w.calls).not.toContain("eva_whatsapp_chat_session_save");
  });

  it("PIN antes, número novo, código no novo digitado na conversa antiga, aviso aos dois", async () => {
    const first = await ctx.turn("Quero trocar meu número");
    expect(ctx.w.session?.step).toBe("PHONE_CHANGE_PIN");
    expect(texts(first)[0]).toContain("PIN");

    const wrong = await ctx.turn("[PIN recebido]", { kind: "PIN", value: "9876" });
    expect(texts(wrong)[0]).toContain("PIN incorreto");
    await ctx.turn("[PIN recebido]", { kind: "PIN", value: "1234" });
    expect(ctx.w.session?.step).toBe("PHONE_CHANGE_NEW");

    const sent = await ctx.turn("(11) 98765-4321");
    expect(ctx.w.session?.step).toBe("PHONE_CHANGE_OTP");
    expect(sent.kind).toBe("reply");
    if (sent.kind !== "reply") return;
    const [code, ask] = sent.messages;
    expect(code.destination).toBe("+5511987654321");
    expect(code.text).toContain(ctx.w.code);
    expect(code.transactional).toEqual({ reason: "troca_numero", origin: "sistema" });
    expect(code.auditContent).not.toContain(ctx.w.code);
    expect(ask.destination).toBeUndefined();
    expect(ask.text).not.toContain(ctx.w.code);
    expect(sent.deliveryFailure?.restore).toMatchObject({ step: "PHONE_CHANGE_NEW" });

    const bad = await ctx.turn("[código recebido]", { kind: "OTP", value: "000000" });
    expect(texts(bad)[0]).toContain("Código incorreto");
    const done = await ctx.turn("[código recebido]", { kind: "OTP", value: ctx.w.code });
    expect(done.kind).toBe("reply");
    if (done.kind !== "reply") return;
    expect(done.messages[0].destination).toBeUndefined();
    expect(done.messages[0].text).toContain("final 4321");
    expect(done.messages[1].destination).toBe("+5511987654321");
    expect(done.messages[1].transactional).toEqual({ reason: "troca_numero", origin: "sistema" });
    expect(ctx.w.session?.flow).toBe("MENU");
  });

  it("número já usado em outra conta: pede outro, sem enviar código", async () => {
    ctx.w.pinOk = true;
    await ctx.turn("trocar o número");
    expect(ctx.w.session?.step).toBe("PHONE_CHANGE_NEW");
    const result = await ctx.turn("11 90000-0000");
    expect(texts(result)[0]).toContain("Não foi possível usar este número");
    expect(result.kind === "reply" && result.messages.some((m) => m.destination)).toBe(false);
    expect(texts(result)[0]).not.toContain("outra conta");
  });

  it("PIN criado ou trocado há menos de 24 h: recusa e volta ao menu", async () => {
    ctx.w.recent = true;
    const result = await ctx.turn("quero mudar meu celular");
    expect(texts(result)[0]).toContain("24 horas");
    expect(ctx.w.session?.flow).toBe("MENU");
  });
});

describe("esqueci o PIN (E3)", () => {
  it("quem esqueceu o PIN não recebe 'Digite o PIN' quando o código não sai", async () => {
    const ctx = world();
    ctx.w.session = { ...baseSession(), holderPhone: false };
    const result = await ctx.turn("esqueci o pin");
    expect(result.kind).toBe("reply");
    if (result.kind !== "reply") return;
    expect(result.deliveryFailure?.text).toBe(CODE_DELIVERY_FAILED_FORGOT_PIN);
    expect(result.deliveryFailure?.text).not.toContain("Digite o PIN");
  });

  it("quem estava no passo do PIN e pediu CÓDIGO ainda pode digitar o PIN", async () => {
    const ctx = world();
    ctx.w.session = {
      ...baseSession(),
      holderPhone: false,
      flow: "PIN_VERIFY",
      step: "PIN_VERIFY",
    };
    const result = await ctx.turn("codigo");
    expect(result.kind === "reply" && result.deliveryFailure?.text).toBe(CODE_DELIVERY_FAILED);
  });
});
