// F11: incluir dependente e pedir retorno pelo WhatsApp (flags desligadas por padrão no banco).
import { describe, expect, it, vi } from "vitest";
import { runConsultaTurn } from "../../supabase/functions/_shared/whatsapp-chat-consulta";
import {
  detectConsultaIntent,
  detectDependenteIntent,
  detectRetornoIntent,
} from "../../supabase/functions/_shared/whatsapp-consulta";
import type {
  ChatDeps,
  ChatSessionView,
  ChatTurnResult,
} from "../../supabase/functions/_shared/whatsapp-chat-registration";

const CONV = "c0000000-0000-4000-8000-0000000000f1";
const CONTRACT = "d0000000-0000-4000-8000-0000000000f1";
const VALID_CPF = "52998224725";

function world(
  opts: { vagas?: Record<string, unknown>; assignError?: string; retorno?: boolean } = {},
) {
  const w = {
    state: null as null | { step: string; data: Record<string, unknown> },
    portal: [] as { fn: string; args: Record<string, unknown> }[],
    events: [] as string[],
    vagas: opts.vagas ?? {
      outcome: "READY",
      contractId: CONTRACT,
      slotNo: 2,
      freeSlots: 2,
      capacity: 3,
    },
  };
  const session = {
    id: "s",
    flow: "MENU",
    step: "MENU",
    returnStep: null,
    status: "ACTIVE",
    invalidCount: 0,
    registered: true,
    authorized: true,
    pinLocked: false,
  } as unknown as ChatSessionView;
  const deps = {
    rpc: async (fn: string, args: Record<string, unknown>) => {
      switch (fn) {
        case "eva_whatsapp_chat_session_save":
          return { data: { enabled: true, session }, error: null };
        case "eva_whatsapp_consulta_scope":
          return {
            data: {
              outcome: "READY",
              empresaId: "e",
              productId: "p",
              clientId: "h",
              dependents: [],
            },
            error: null,
          };
        case "eva_whatsapp_consulta_state_get":
          return {
            data: w.state
              ? { active: true, step: w.state.step, data: w.state.data }
              : { active: false },
            error: null,
          };
        case "eva_whatsapp_consulta_state_set":
          w.state = {
            step: args.p_step as string,
            data: (args.p_data as Record<string, unknown>) ?? {},
          };
          return { data: true, error: null };
        case "eva_whatsapp_consulta_state_clear":
          w.state = null;
          return { data: true, error: null };
        case "eva_whatsapp_dependente_vagas":
          return { data: w.vagas, error: null };
        case "eva_whatsapp_dependente_event":
          w.events.push(args.p_event as string);
          return { data: true, error: null };
        case "eva_whatsapp_retorno_info":
          return { data: { enabled: opts.retorno ?? true }, error: null };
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
    callPortalEdge: async () => ({ status: 404, body: null }),
    callPortalRpc: async (fn: string, args: Record<string, unknown>) => {
      w.portal.push({ fn, args });
      if (fn === "eva_patient_plan_dependent_slot_assign")
        return opts.assignError
          ? { data: null, error: { code: "42501", message: opts.assignError } }
          : { data: { assigned: true }, error: null };
      return { data: null, error: { code: "404" } };
    },
    sha256Hex: async (v: string) => v.length.toString(16).padStart(8, "0").repeat(8),
    randomHex: (n: number) => "ab".repeat(n),
    links: { terms: "t", privacy: "p", portal: "u" },
    log: vi.fn(),
  } as unknown as ChatDeps;
  return { w, deps };
}

const text = (r: ChatTurnResult | null) =>
  r && r.kind === "reply" ? r.messages.map((m) => m.text).join("\n") : "";

describe("detecção de pedido", () => {
  it("dependente: só inclusão, não consulta para o filho", () => {
    expect(detectDependenteIntent("quero incluir minha esposa no plano")).toBe(true);
    expect(detectDependenteIntent("Adicionar um dependente")).toBe(true);
    expect(detectDependenteIntent("quero marcar consulta para o meu filho")).toBe(false);
    expect(detectDependenteIntent("quero uma consulta")).toBe(false);
  });
  it("retorno é reconhecido e consulta nova segue igual", () => {
    expect(detectRetornoIntent("quero marcar o retorno da consulta")).toBe(true);
    expect(detectRetornoIntent("preciso de uma consulta de retorno")).toBe(true);
    expect(detectRetornoIntent("quero agendar com dermatologista")).toBe(false);
    expect(detectConsultaIntent("quero uma consulta")).toBe("pedir");
  });
});

describe("incluir dependente pelo WhatsApp", () => {
  it("pede CPF e celular quando há vaga e não guarda CPF no estado", async () => {
    const { w, deps } = world();
    const r = await runConsultaTurn(deps, {
      conversationId: CONV,
      text: "quero incluir minha esposa",
    });
    expect(text(r)).toContain("CPF e o celular");
    expect(text(r)).toContain("degustação");
    expect(w.state?.step).toBe("DEP_DATA");
    expect(JSON.stringify(w.state)).not.toContain(VALID_CPF);
  });

  it("grava a vaga pela RPC do portal com CPF lacrado e celular", async () => {
    const { w, deps } = world();
    await runConsultaTurn(deps, { conversationId: CONV, text: "quero incluir minha esposa" });
    const r = await runConsultaTurn(deps, {
      conversationId: CONV,
      text: "[CPF recebido] celular (11) 98888-7777",
      sealedCpf: VALID_CPF,
    });
    expect(text(r)).toContain("incluído");
    const call = w.portal.find((c) => c.fn === "eva_patient_plan_dependent_slot_assign");
    expect(call?.args).toMatchObject({
      p_contract_id: CONTRACT,
      p_slot_no: 2,
      p_cpf: VALID_CPF,
      p_phone: "11988887777",
    });
    expect(w.events).toContain("whatsapp.dependente.incluido");
    expect(w.state).toBeNull();
  });

  it("sem plano pago (degustação, cortesia) não inclui", async () => {
    const { w, deps } = world({ vagas: { outcome: "NO_PLAN" } });
    const r = await runConsultaTurn(deps, { conversationId: CONV, text: "adicionar dependente" });
    expect(text(r)).toContain("plano pago");
    expect(w.portal).toHaveLength(0);
    expect(w.events).toContain("whatsapp.dependente.sem_plano");
  });

  it("plano cheio recusa e avisa", async () => {
    const { w, deps } = world({ vagas: { outcome: "FULL", capacity: 1 } });
    const r = await runConsultaTurn(deps, { conversationId: CONV, text: "incluir meu filho" });
    expect(text(r)).toContain("todas as vagas");
    expect(w.events).toContain("whatsapp.dependente.sem_vaga");
    expect(w.state).toBeNull();
  });

  it("flag desligada (DESLIGADO) deixa o fluxo normal responder", async () => {
    const { deps } = world({ vagas: { outcome: "DESLIGADO" } });
    expect(
      await runConsultaTurn(deps, { conversationId: CONV, text: "incluir meu filho" }),
    ).toBeNull();
  });

  it("CPF ausente ou celular ausente repete o pedido sem chamar o portal", async () => {
    const { w, deps } = world();
    await runConsultaTurn(deps, { conversationId: CONV, text: "incluir meu filho" });
    const r = await runConsultaTurn(deps, {
      conversationId: CONV,
      text: "[CPF recebido]",
      sealedCpf: VALID_CPF,
    });
    expect(text(r)).toContain("celular");
    expect(w.portal).toHaveLength(0);
    const r2 = await runConsultaTurn(deps, { conversationId: CONV, text: "11 98888 7777" });
    expect(text(r2)).toContain("CPF válido");
  });

  it("erro do banco (CPF em outro plano) vira mensagem clara e limpa o passo", async () => {
    const { w, deps } = world({ assignError: "patient_plan_slot_identity_conflict" });
    await runConsultaTurn(deps, { conversationId: CONV, text: "incluir meu filho" });
    const r = await runConsultaTurn(deps, {
      conversationId: CONV,
      text: "[CPF recebido] 11988887777",
      sealedCpf: VALID_CPF,
    });
    expect(text(r)).toContain("outro plano ativo");
    expect(w.state).toBeNull();
  });
});

describe("correções da revisão", () => {
  it("o marcador do CPF não vira dígito nem apaga o celular, e o texto não promete número seguro", async () => {
    const { w, deps } = world();
    const first = await runConsultaTurn(deps, { conversationId: CONV, text: "incluir meu filho" });
    expect(text(first)).not.toContain("será o número seguro");
    expect(text(first)).toContain("confirmar o próprio código");
    await runConsultaTurn(deps, {
      conversationId: CONV,
      text: "[CPF recebido] 55 (11) 98888-7777 [x 123]",
      sealedCpf: VALID_CPF,
    });
    const call = w.portal.find((c) => c.fn === "eva_patient_plan_dependent_slot_assign");
    expect(call?.args.p_phone).toBe("11988887777");
  });
});

describe("retorno (a LSX agenda)", () => {
  it("com a flag ligada responde sem abrir agendamento nem cobrar", async () => {
    const { w, deps } = world();
    const r = await runConsultaTurn(deps, {
      conversationId: CONV,
      text: "quero marcar o retorno da consulta",
    });
    expect(text(r)).toContain("equipe médica");
    expect(w.state).toBeNull();
    expect(w.portal).toHaveLength(0);
  });
  it("no meio de outro passo encerra o passo e responde", async () => {
    const { w, deps } = world();
    w.state = { step: "SPECIALTY", data: {} };
    const r = await runConsultaTurn(deps, {
      conversationId: CONV,
      text: "quero marcar o retorno da consulta",
    });
    expect(text(r)).toContain("equipe médica");
    expect(w.state).toBeNull();
  });
  it("com a flag desligada não muda o comportamento", async () => {
    const { deps } = world({ retorno: false });
    const r = await runConsultaTurn(deps, {
      conversationId: CONV,
      text: "quero marcar o retorno da consulta",
    });
    expect(r).toBeNull();
  });
});
