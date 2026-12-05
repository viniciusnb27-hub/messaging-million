// Fix F13 (teste real do dono, 29/10): consulta de cadastro só leitura, CPF enviado antes do
// cadastro reaproveitado e data de nascimento por extenso. Banco falso que segue o contrato das RPCs.
import { describe, expect, it } from "vitest";
import {
  accountStatusText,
  isAccountQuestion,
  normalizeAnswer,
  runWhatsAppChatTurn,
  type ChatDeps,
  type ChatSessionView,
} from "../../supabase/functions/_shared/whatsapp-chat-registration";
import {
  classifySensitiveInbound,
  SENSITIVE_PLACEHOLDERS,
} from "../../supabase/functions/_shared/whatsapp-chat-sensitive";

const CONVERSATION = "c0000000-0000-4000-8000-0000000000d1";
const CPF = "52998224725";

function session(over: Partial<ChatSessionView> = {}): ChatSessionView {
  return {
    id: "s1",
    flow: "REGISTRATION",
    step: "ASK_BIRTH_DATE",
    returnStep: null,
    status: "ACTIVE",
    invalidCount: 0,
    fullName: "Maria Souza",
    hasBirthDate: false,
    hasCpf: false,
    dependents: [],
    draftDependentName: null,
    consentAccepted: false,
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
    ...over,
  };
}

function world(initial: ChatSessionView | null, accountOutcome: Record<string, unknown>) {
  const w = {
    session: initial,
    sealed: null as { kind: string; value: string } | null,
    patches: [] as Array<Record<string, unknown>>,
    calls: [] as string[],
    cpfStatus: "FREE",
  };
  const deps: ChatDeps = {
    rpc: async (fn, args) => {
      w.calls.push(fn);
      switch (fn) {
        case "eva_whatsapp_chat_session_load":
          return {
            data: { enabled: true, session: w.session, phoneHasAccount: false },
            error: null,
          };
        case "eva_whatsapp_chat_unseal": {
          const value = w.sealed;
          w.sealed = null;
          return { data: value, error: null };
        }
        case "eva_whatsapp_chat_session_save": {
          const patch = args.p_patch as Record<string, unknown>;
          w.patches.push(patch);
          if (!w.session) w.session = session({ flow: "MENU", step: "MENU" });
          if (typeof patch.flow === "string") w.session.flow = patch.flow;
          if (typeof patch.step === "string") w.session.step = patch.step;
          if (patch.cpf) w.session.hasCpf = w.cpfStatus === "FREE";
          const result = {
            data: { enabled: true, session: w.session, cpfStatus: patch.cpf ? w.cpfStatus : null },
            error: null,
          };
          if (patch.cancel) w.session = null;
          return result;
        }
        case "eva_whatsapp_chat_account_status":
          return { data: accountOutcome, error: null };
        default:
          return { data: null, error: { code: "unexpected" } };
      }
    },
    pinSecret: async () => "s",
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

describe("consulta de cadastro só leitura", () => {
  it("reconhece perguntas sobre o próprio cadastro e ignora o resto", () => {
    for (const text of [
      "Já tenho cadastro?",
      "meu cadastro está ativo?",
      "já me cadastrei, consegui concluir o cadastro",
      "minha conta está ativa?",
    ])
      expect(isAccountQuestion(normalizeAnswer(text)), text).toBe(true);
    for (const text of [
      "quanto custa o plano?",
      "já tenho plano de saúde",
      "quero me cadastrar",
      "oi",
    ])
      expect(isAccountQuestion(normalizeAnswer(text)), text).toBe(false);
  });

  it("cadastro ativo responde sim (com ou sem plano) sem expor dado", async () => {
    const { turn, w } = world(null, { outcome: "ACTIVE", hasPlan: true });
    const result = await turn("Meu cadastro está ativo?");
    expect(result.kind).toBe("reply");
    if (result.kind !== "reply") return;
    expect(result.messages[0].text).toContain("cadastro na MobiMedical está ativo");
    expect(result.messages[0].text).toContain("plano também");
    expect(w.calls).toContain("eva_whatsapp_chat_account_status");
    expect(accountStatusText({ outcome: "ACTIVE", hasPlan: false }, "https://p")).toContain(
      "ainda não tem um plano ativo",
    );
  });

  it("sem cadastro: resposta clara; indisponível: cai no fluxo normal", async () => {
    const none = world(null, { outcome: "NONE" });
    const r1 = await none.turn("já tenho cadastro?");
    expect(r1.kind === "reply" && r1.messages[0].text).toContain("Não encontrei um cadastro ativo");
    const off = world(null, { outcome: "UNAVAILABLE" });
    expect((await off.turn("já tenho cadastro?")).kind).toBe("pass");
  });
});

describe("CPF enviado antes de começar o cadastro", () => {
  it("fica só na sessão e o cadastro não pede o CPF de novo", async () => {
    const { turn, w } = world(null, { outcome: "NONE" });
    const first = await turn("[CPF recebido]", { kind: "CPF", value: CPF });
    expect(first).toMatchObject({ kind: "pass", unusedSealedCpf: CPF });
    expect(w.patches[0]).toMatchObject({ cpf: CPF, flow: "MENU", step: "MENU" });
    expect(w.session?.hasCpf).toBe(true);
    w.session = session({ hasCpf: true });
    const second = await turn("[data de nascimento recebida]", {
      kind: "BIRTH_DATE",
      value: "02/08/1999",
    });
    expect(second.kind).toBe("reply");
    expect(w.patches.at(-1)).toMatchObject({ step: "ASK_DEPENDENTS" });
  });

  it("sem CPF guardado o passo ASK_CPF continua como antes", async () => {
    const { turn, w } = world(session({ hasCpf: false }), { outcome: "NONE" });
    await turn("[data de nascimento recebida]", { kind: "BIRTH_DATE", value: "02/08/1999" });
    expect(w.patches.at(-1)).toMatchObject({ step: "ASK_CPF" });
  });

  it("CPF de conta existente não deixa a sessão ligada a ela", async () => {
    const { turn, w } = world(null, { outcome: "NONE" });
    w.cpfStatus = "OTHER_ACCOUNT";
    await turn("[CPF recebido]", { kind: "CPF", value: CPF });
    expect(w.patches.at(-1)).toMatchObject({ cancel: true });
    expect(w.session).toBeNull();
  });
});

describe("data de nascimento por extenso", () => {
  const date = (text: string) => classifySensitiveInbound(text, "BIRTH_DATE");
  it("aceita dia de mês de ano, com e sem acento, e normaliza para dd/mm/aaaa", () => {
    for (const [text, value] of [
      ["02 de agosto de 1999", "02/08/1999"],
      ["nasci em 2 de Agosto de 1999", "02/08/1999"],
      ["25 de março de 1985", "25/03/1985"],
      ["25 marco 85", "25/03/1985"],
      ["1 de janeiro de 05", "01/01/2005"],
    ] as const) {
      const out = date(text);
      expect(out.sealed, text).toEqual({ kind: "BIRTH_DATE", value });
      expect(out.content).toContain(SENSITIVE_PLACEHOLDERS.BIRTH_DATE);
      expect(out.content).not.toMatch(/\d{2}/);
    }
  });
  it("2/8/99 e 02/08/1999 viram dd/mm/aaaa; oito dígitos continuam valendo", () => {
    expect(date("2/8/99").sealed?.value).toBe("02/08/1999");
    expect(date("02/08/1999").sealed?.value).toBe("02/08/1999");
    expect(date("02081999").sealed?.value).toBe("02/08/1999");
  });
  it("texto sem data não é lacrado e fora do passo da data nada muda", () => {
    expect(date("não sei").sealed).toBeNull();
    expect(classifySensitiveInbound("02 de agosto de 1999", null).sealed).toBeNull();
  });
});
