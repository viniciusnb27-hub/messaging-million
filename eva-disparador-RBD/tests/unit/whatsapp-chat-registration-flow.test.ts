// MobiMedical pelo WhatsApp: a máquina de estados do cadastro, do PIN e do pagamento,
// com um banco falso que segue o contrato das RPCs eva_whatsapp_chat_* (a regra de verdade
// está no SQL e no pgTAP eva_whatsapp_cadastro_chat). Prova que CPF, PIN e nascimento
// nunca voltam numa resposta, nunca ficam no histórico e que o PIN cru nunca sai da Edge.
import { createHmac } from "node:crypto";
import { beforeEach, describe, expect, it } from "vitest";
import {
  consentText,
  expectedSensitiveKind,
  followupText,
  isTrivialPin,
  parseBirthDate,
  runWhatsAppChatTurn,
  startWhatsAppChatRegistration,
  type ChatDeps,
  type ChatSessionView,
  type ChatTurnResult,
} from "../../supabase/functions/_shared/whatsapp-chat-registration";
import {
  classifySensitiveInbound,
  isValidCpf,
} from "../../supabase/functions/_shared/whatsapp-chat-sensitive";

const CONVERSATION = "c0000000-0000-4000-8000-0000000000c1";
const HOLDER_CPF = "52998224725";
const DEPENDENT_CPF = "11144477735";
const PIN = "4821";
const BIRTH = "14/07/1983";
const secretOf = (pin: string) => createHmac("sha256", "pepper-de-teste").update(pin).digest("hex");

type Call = { fn: string; args: Record<string, unknown> };

function fakeWorld() {
  const w = {
    calls: [] as Call[],
    history: [] as string[],
    sealed: new Map<string, { kind: string; value: string }>(),
    session: null as (ChatSessionView & { cpf?: string | null }) | null,
    pinPending: null as string | null,
    dependents: [] as { name: string; cpf: string; phone: string }[],
    draftDependentCpf: null as string | null,
    resets: 0,
    draftDependent: null as string | null,
    accountPin: null as string | null,
    pinFailures: 0,
    pinVerifiedUntil: 0,
    otpVerified: false,
    phoneHasAccount: false,
    fidelityFlag: false,
    consentSha: null as string | null,
    existingCpf: null as null | { samePhone: boolean; firstAccess?: boolean },
    checkout: { status: 200, body: {} as unknown },
    portal: [] as Array<{ fn: string; body: Record<string, unknown>; auth: unknown }>,
    deviceOpen: 0,
    signOuts: 0,
    created: [] as Array<Record<string, unknown>>,
    logs: [] as Array<{ event: string; context?: Record<string, unknown> }>,
  };
  const view = (): ChatSessionView | null =>
    w.session && {
      ...w.session,
      dependents: w.dependents.map(({ name }) => ({ name })),
      draftDependentName: w.draftDependent,
      pinPending: w.pinPending !== null,
      authorized:
        w.session.registered && (w.session.holderPhone || w.pinVerifiedUntil > Date.now()),
      pinLocked: w.pinFailures >= 5,
    };
  const fresh = (): ChatSessionView & { cpf?: string | null } => ({
    id: "s0000000-0000-4000-8000-000000000001",
    flow: "REGISTRATION",
    step: "ASK_NAME",
    returnStep: null,
    status: "ACTIVE",
    invalidCount: 0,
    fullName: null,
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
    cpf: null,
  });
  const fail = (message: string) => ({ data: null, error: { code: "22023", message } });
  const ok = (data: unknown) => ({ data, error: null });

  const rpc: ChatDeps["rpc"] = async (fn, args) => {
    w.calls.push({ fn, args });
    switch (fn) {
      case "eva_whatsapp_chat_session_load":
        return ok({ enabled: true, session: view(), phoneHasAccount: w.phoneHasAccount });
      case "eva_whatsapp_chat_aceite_fidelidade":
        return ok(w.fidelityFlag);
      case "eva_whatsapp_chat_unseal": {
        const value = w.sealed.get(args.p_message_id as string) ?? null;
        w.sealed.delete(args.p_message_id as string);
        return ok(value);
      }
      case "eva_whatsapp_chat_session_save": {
        const patch = args.p_patch as Record<string, unknown>;
        let cpfStatus: string | null = null;
        // Like the SQL: a refused value raises before anything changes.
        if (patch.addDependent && typeof patch.addDependent === "object") {
          const raw = (patch.addDependent as { phone: string }).phone;
          if (raw !== "SAME" && !/^(55)?\d{2}9\d{8}$/.test(raw.replace(/\D/g, "")))
            return fail("patient_dependent_phone_invalid");
        }
        if (!w.session || w.session.status !== "ACTIVE") {
          w.session = fresh();
          w.dependents = [];
          w.pinPending = null;
        }
        const s = w.session;
        if (typeof patch.flow === "string") s.flow = patch.flow;
        if (typeof patch.step === "string") s.step = patch.step;
        if ("returnStep" in patch) s.returnStep = (patch.returnStep as string) || null;
        if (typeof patch.invalidCount === "number") s.invalidCount = patch.invalidCount;
        if (typeof patch.planCode === "string") s.planCode = patch.planCode;
        if (typeof patch.checkoutStatus === "string") s.checkoutStatus = patch.checkoutStatus;
        if (typeof patch.fullName === "string") s.fullName = patch.fullName;
        if (typeof patch.birthDate === "string") s.hasBirthDate = true;
        if (typeof patch.cpf === "string") {
          if (!isValidCpf(patch.cpf)) return fail("whatsapp_chat_cpf_invalid");
          if (w.existingCpf?.firstAccess) {
            // Like the SQL: the session is not linked to the account.
            cpfStatus = "FIRST_ACCESS";
          } else if (w.existingCpf) {
            cpfStatus = w.existingCpf.samePhone ? "SAME_PHONE_ACCOUNT" : "OTHER_ACCOUNT";
            s.registered = true;
            s.holderPhone = w.existingCpf.samePhone;
            w.accountPin = secretOf(PIN);
          } else {
            s.cpf = patch.cpf;
            s.hasCpf = true;
            cpfStatus = "FREE";
          }
        }
        if (patch.useExistingAccount) {
          s.registered = true;
          s.holderPhone = true;
          w.accountPin = w.accountPin ?? secretOf(PIN);
        }
        if (patch.clearDraft) {
          s.fullName = null;
          s.cpf = null;
          s.hasCpf = false;
          s.hasBirthDate = false;
          w.dependents = [];
        }
        if (patch.draftDependent === null) w.draftDependent = null;
        else if (patch.draftDependent && typeof patch.draftDependent === "object")
          w.draftDependent = (patch.draftDependent as { name: string }).name;
        if (typeof patch.draftDependentCpf === "string") {
          if (
            patch.draftDependentCpf === s.cpf ||
            w.dependents.some((d) => d.cpf === patch.draftDependentCpf)
          )
            return fail("whatsapp_chat_dependent_duplicate");
          w.draftDependentCpf = patch.draftDependentCpf;
        }
        if (patch.addDependent && typeof patch.addDependent === "object") {
          const raw = (patch.addDependent as { phone: string }).phone;
          const phone = raw === "SAME" ? "5511988887777" : raw.replace(/\D/g, "");
          if (!/^(55)?\d{2}9\d{8}$/.test(phone)) return fail("patient_dependent_phone_invalid");
          w.dependents.push({
            name: w.draftDependent ?? "",
            cpf: w.draftDependentCpf ?? "",
            phone: phone.startsWith("55") ? phone : `55${phone}`,
          });
          w.draftDependent = null;
          w.draftDependentCpf = null;
        }
        if (typeof patch.consentTextSha256 === "string") {
          s.consentAccepted = true;
          w.consentSha = patch.consentTextSha256;
        }
        if (typeof patch.pinPendingSecret === "string") w.pinPending = patch.pinPendingSecret;
        if (patch.clearPinPending) w.pinPending = null;
        if (patch.cancel || patch.status === "HUMAN") {
          s.status = patch.cancel ? "CANCELLED" : "HUMAN";
          s.fullName = null;
          s.cpf = null;
          w.dependents = [];
          w.pinPending = null;
        }
        return ok({ enabled: true, session: view(), cpfStatus });
      }
      case "eva_whatsapp_chat_pin_pending_matches":
        return ok(w.pinPending !== null && w.pinPending === args.p_pin_secret);
      case "eva_whatsapp_chat_registration_reserve":
        return ok({
          outcome: "RESERVED",
          challengeId: "ch-1",
          phone: "+5511988887777",
          fullName: w.session?.fullName,
          sessionId: w.session?.id,
        });
      case "eva_whatsapp_chat_registration_complete": {
        if (args.p_pin_secret !== w.pinPending) return ok({ outcome: "UNAVAILABLE" });
        const s = w.session!;
        w.accountPin = args.p_pin_secret as string;
        Object.assign(s, {
          registered: true,
          holderPhone: true,
          pinConfigured: true,
          fullName: null,
          cpf: null,
          hasCpf: false,
          flow: "CHECKOUT",
          step: "REGISTERED",
        });
        w.pinPending = null;
        return ok({ outcome: "COMPLETED", userId: "u-1" });
      }
      case "eva_whatsapp_chat_plan_options":
        return ok([
          { planCode: "INDIVIDUAL", amountCents: 3990, totalLives: 1 },
          { planCode: "DUAL", amountCents: 5990, totalLives: 2 },
          { planCode: "FAMILY", amountCents: 9990, totalLives: 4 },
        ]);
      case "eva_whatsapp_chat_native_context":
        return ok(
          view()?.authorized
            ? {
                outcome: "READY",
                userId: "u-1",
                phone: "+5511988887777",
                credentialVersion: 1,
                needsCredential: false,
              }
            : { outcome: "NOT_AUTHORIZED" },
        );
      case "eva_whatsapp_chat_device_open":
        w.deviceOpen++;
        return ok({ outcome: "OPEN" });
      case "eva_whatsapp_chat_device_close":
        w.deviceOpen--;
        return ok(true);
      case "eva_whatsapp_chat_checkout_input":
        return ok({
          outcome: "READY",
          planCode: w.session?.planCode,
          dependentCpfs: w.dependents.map((d) => d.cpf),
          dependentPhones: w.dependents.map((d) => d.phone),
        });
      case "eva_whatsapp_chat_pin_verify": {
        if (w.pinFailures >= 5) return ok({ outcome: "LOCKED" });
        if (args.p_pin_secret === w.accountPin) {
          w.pinFailures = 0;
          w.pinVerifiedUntil = Date.now() + 15 * 60_000;
          return ok({ outcome: "OK" });
        }
        w.pinFailures++;
        return ok({
          outcome: w.pinFailures >= 5 ? "LOCKED" : "WRONG",
          remaining: 5 - w.pinFailures,
        });
      }
      case "eva_whatsapp_chat_otp_issue":
        return ok(
          w.session?.holderPhone
            ? { outcome: "HOLDER_PHONE" }
            : {
                outcome: "ISSUED",
                code: "654321",
                destination: "+5511988887777",
                destinationHint: "7777",
              },
        );
      case "eva_whatsapp_chat_otp_verify":
        w.otpVerified = args.p_code === "654321";
        if (w.otpVerified) w.pinVerifiedUntil = Date.now() + 15 * 60_000;
        return ok({ outcome: w.otpVerified ? "OK" : "WRONG" });
      case "eva_whatsapp_chat_pin_reset":
        if (!(w.session?.holderPhone || w.otpVerified) || args.p_pin_secret !== w.pinPending)
          return ok({ outcome: "UNAVAILABLE" });
        w.resets++;
        w.accountPin = args.p_pin_secret as string;
        w.pinFailures = 0;
        w.pinVerifiedUntil = Date.now() + 15 * 60_000;
        w.pinPending = null;
        return ok({ outcome: "OK" });
      default:
        throw new Error(`unexpected rpc ${fn}`);
    }
  };

  const deps: ChatDeps = {
    rpc,
    pinSecret: async (pin) => secretOf(pin),
    createPatientUser: async (input) => {
      w.created.push(input);
      return "u-1";
    },
    rebindPatientUser: async () => true,
    setNativeCredential: async () => true,
    signInNative: async () => ({
      accessToken: "patient-access-token",
      sessionId: "7d0f6c1e-4b9a-4c51-9a77-2f1c3b5d9e01",
      signOut: async () => {
        w.signOuts++;
      },
    }),
    callPortalEdge: async (fn, body, auth) => {
      w.portal.push({ fn, body, auth });
      return w.checkout;
    },
    callPortalRpc: async (fn, body, auth) => {
      w.portal.push({ fn, body, auth });
      return { data: { outcome: "GRANTED" }, error: null };
    },
    sha256Hex: async (value) => createHmac("sha256", "x").update(value).digest("hex"),
    randomHex: (bytes) => "ab".repeat(bytes),
    links: {
      terms: "https://app.mobimedical.com.br/termos",
      privacy: "https://app.mobimedical.com.br/privacidade",
      portal: "https://app.mobimedical.com.br",
    },
    log: (event, context) => w.logs.push({ event, context }),
  };

  let counter = 0;
  /** What the webhook does (seal + redact), then the chat turn of process-message. */
  const say = async (text: string): Promise<ChatTurnResult & { stored: string }> => {
    const id = `m${++counter}`;
    const expected = w.session?.status === "ACTIVE" ? expectedSensitiveKind(w.session.step) : null;
    const classified = classifySensitiveInbound(text, expected);
    w.history.push(classified.content);
    if (classified.sealed) w.sealed.set(id, classified.sealed);
    const result = await runWhatsAppChatTurn(deps, {
      conversationId: CONVERSATION,
      messageId: id,
      text: classified.content,
    });
    if (result.kind === "reply")
      for (const message of result.messages) w.history.push(message.auditContent ?? message.text);
    return { ...result, stored: classified.content };
  };
  return Object.assign(w, { deps, say });
}

const texts = (result: ChatTurnResult) =>
  result.kind === "reply" ? result.messages.map((message) => message.text).join("\n") : "";

let world: ReturnType<typeof fakeWorld>;
beforeEach(() => {
  world = fakeWorld();
});

async function registerUntilPin() {
  const start = await startWhatsAppChatRegistration(world.deps, CONVERSATION);
  expect(start).toContain("Qual é o seu nome completo?");
  expect(texts(await world.say("Maria Souza"))).toContain("data de nascimento");
  expect(texts(await world.say(BIRTH))).toContain("CPF");
  expect(texts(await world.say("529.982.247-25"))).toContain("dependentes");
}

describe("MobiMedical pelo WhatsApp: cadastro, PIN e pagamento pelo chat", () => {
  it("cadastro completo com dependente, consentimento, PIN, plano e link PIX", async () => {
    await registerUntilPin();
    expect(texts(await world.say("sim"))).toContain("nome completo do dependente");
    expect(texts(await world.say("João Souza"))).toContain("nascimento de João Souza");
    expect(texts(await world.say("10/10/2015"))).toContain("CPF de João Souza");
    expect(texts(await world.say("111.444.777-35"))).toContain("celular (WhatsApp) de João Souza");
    expect(texts(await world.say("1133334444"))).toContain("precisa ter DDD e ser um celular");
    expect(texts(await world.say("meu"))).toContain("João Souza incluído(a)");
    const consent = await world.say("não");
    expect(texts(consent)).toBe(consentText(world.deps.links));
    expect(texts(consent)).toContain("Termos de Uso (https://app.mobimedical.com.br/termos)");
    expect(texts(consent)).toContain(
      "Política de Privacidade (https://app.mobimedical.com.br/privacidade)",
    );
    expect(texts(await world.say("Autorizo"))).toContain("crie um PIN de 4 números");
    expect(texts(await world.say("1234"))).toContain("fácil de adivinhar");
    expect(texts(await world.say(PIN))).toContain("Digite o PIN de novo");

    const done = await world.say(PIN);
    const reply = texts(done);
    expect(reply).toContain("Sua conta MobiMedical foi criada");
    expect(reply).toContain("primeira consulta é grátis");
    // Titular + 1 dependente: só planos com 2 vidas ou mais.
    expect(reply).not.toContain("Individual");
    expect(reply).toContain("1. Duplo: R$ 59,90 por mês");
    expect(world.created).toEqual([
      {
        phone: "+5511988887777",
        fullName: "Maria Souza",
        challengeId: "ch-1",
        sessionId: expect.any(String),
      },
    ]);

    expect(texts(await world.say("1"))).toContain(
      "Plano Duplo: R$ 59,90 por mês. Dependentes: João Souza.",
    );
    world.checkout = {
      status: 200,
      body: {
        status: "CREATED",
        paymentUrl: "https://www.asaas.com/i/abc",
        pix: { copyPaste: "00020126PIXCOPIAECOLA" },
      },
    };
    const paid = texts(await world.say("sim"));
    expect(paid).toContain("https://www.asaas.com/i/abc");
    expect(paid).toContain("00020126PIXCOPIAECOLA");
    const checkout = world.portal.find((call) => call.fn === "eva-patient-plan-checkout")!;
    expect(checkout.body).toMatchObject({
      plan_code: "DUAL",
      dependent_cpfs: [DEPENDENT_CPF],
      // Minor without a phone: the holder's mobile, as the portal accepts.
      dependent_phones: ["5511988887777"],
    });
    expect(checkout.body.idempotency_key).toMatch(
      /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/,
    );
    expect(checkout.auth).toEqual({ accessToken: "patient-access-token", proof: "ab".repeat(32) });
    // The 10-minute device and the native session never outlive the portal call.
    expect(world.deviceOpen).toBe(0);
    // Dependent slot claim, first free visit and checkout: three short sessions, all closed.
    expect(world.signOuts).toBe(3);

    // Asking again replays the same request (same idempotency key).
    await world.say("me manda o link de novo");
    const checkouts = world.portal.filter((call) => call.fn === "eva-patient-plan-checkout");
    expect(checkouts).toHaveLength(2);
    expect(checkouts[1].body.idempotency_key).toBe(checkouts[0].body.idempotency_key);
  });

  it("CPF, PIN e nascimento nunca ficam no histórico, numa resposta, num log; o PIN cru nunca sai", async () => {
    await registerUntilPin();
    await world.say("não");
    await world.say("Autorizo");
    await world.say(PIN);
    await world.say(PIN);
    const everything = [...world.history, JSON.stringify(world.logs)].join("\n");
    for (const secret of [HOLDER_CPF, "529.982.247-25", BIRTH, "1983", PIN])
      expect(everything).not.toContain(secret);
    expect(world.history).toContain("[CPF recebido]");
    expect(world.history).toContain("[PIN recebido]");
    expect(world.history).toContain("[data de nascimento recebida]");
    // The raw PIN never goes to any RPC: only the portal's HMAC secret does.
    const rpcPayloads = JSON.stringify(world.calls);
    expect(rpcPayloads).not.toMatch(/"4821"/);
    expect(rpcPayloads).toContain(secretOf(PIN));
    // The CPF goes to the database only as the draft step (and from there to the patient).
    const cpfCalls = world.calls.filter((call) => JSON.stringify(call.args).includes(HOLDER_CPF));
    expect(cpfCalls.map((call) => call.fn)).toEqual(["eva_whatsapp_chat_session_save"]);
    // Every sealed value was read once and deleted.
    expect(world.sealed.size).toBe(0);
  });

  it("resposta inválida repete o passo com ajuda; voltar e cancelar funcionam", async () => {
    await startWhatsAppChatRegistration(world.deps, CONVERSATION);
    expect(texts(await world.say("Maria"))).toContain("nome e sobrenome");
    await world.say("Maria Souza");
    expect(texts(await world.say("ontem"))).toContain("dia/mês/ano");
    expect(texts(await world.say("31/02/1990"))).toContain("não parece válida");
    const minor = texts(await world.say("01/01/2015"));
    expect(minor).toContain("18 anos");
    expect(minor).toContain("ATENDENTE");
    expect(texts(await world.say("voltar"))).toContain("nome completo");
    const cancel = texts(await world.say("cancelar"));
    expect(cancel).toContain("apagados");
    expect(world.session?.status).toBe("CANCELLED");
    expect(world.session?.fullName).toBeNull();
  });

  it("dúvida no meio do passo vai para a IA, com o passo logo depois", async () => {
    await startWhatsAppChatRegistration(world.deps, CONVERSATION);
    await world.say("Maria Souza");
    const question = await world.say("pra que vocês precisam da minha data de nascimento?");
    expect(question).toMatchObject({ kind: "llm" });
    expect(question.kind === "llm" && question.reminder).toContain("data de nascimento");
  });

  it("PIN errado na confirmação recomeça o PIN", async () => {
    await registerUntilPin();
    await world.say("não");
    await world.say("Autorizo");
    await world.say(PIN);
    expect(texts(await world.say("4822"))).toContain("Os PINs não conferem");
    expect(world.session?.step).toBe("PIN_CREATE");
    expect(world.created).toHaveLength(0);
  });

  it("CPF que já tem conta com outro celular pede o PIN antes de qualquer ação", async () => {
    world.existingCpf = { samePhone: false };
    await startWhatsAppChatRegistration(world.deps, CONVERSATION);
    await world.say("Maria Souza");
    await world.say(BIRTH);
    expect(texts(await world.say(HOLDER_CPF))).toContain("digite o PIN de 4 números da sua conta");
    expect(texts(await world.say("0000"))).toContain("ainda tem 4 tentativas");
    const menu = texts(await world.say(PIN));
    expect(menu).toContain("PIN confirmado");
    expect(menu).toContain("1. Individual: R$ 39,90 por mês");
    // Forgetting the PIN on another phone: the code goes to the registered WhatsApp.
    world.session!.step = "PIN_VERIFY";
    world.session!.flow = "PIN_VERIFY";
    const code = await world.say("esqueci");
    expect(code.kind === "reply" && code.messages[0].destination).toBe("+5511988887777");
    expect(texts(code)).toContain("WhatsApp cadastrado (final 7777)");
    expect(texts(await world.say("654321"))).toContain("Crie um PIN novo");
  });

  it("CPF de equipe ou sem celular confirmado manda para o primeiro acesso no portal, sem pedir PIN nem código", async () => {
    world.existingCpf = { samePhone: true, firstAccess: true };
    await startWhatsAppChatRegistration(world.deps, CONVERSATION);
    await world.say("Maria Souza");
    await world.say(BIRTH);
    const answer = texts(await world.say(HOLDER_CPF));
    expect(answer).toContain("acesso de paciente ainda não foi ativado");
    expect(answer).toContain("Login ou me cadastrar");
    expect(answer).not.toContain("PIN");
    expect(answer).not.toContain(HOLDER_CPF);
    expect(world.session?.step).toBe("MENU");
    expect(world.session?.registered).toBe(false);
    expect(world.calls.some((c) => c.fn === "eva_whatsapp_chat_otp_issue")).toBe(false);
  });

  it("de outro número: 5 PINs errados travam e o código no WhatsApp cadastrado libera a ação pendente", async () => {
    world.phoneHasAccount = true;
    await startWhatsAppChatRegistration(world.deps, CONVERSATION);
    world.session!.holderPhone = false;
    expect(texts(await world.say("1"))).toContain("Plano Individual");
    expect(texts(await world.say("sim"))).toContain("número diferente do cadastrado");
    for (let i = 0; i < 4; i++) await world.say("0000");
    expect(texts(await world.say("0000"))).toContain("bloqueado");
    const issued = await world.say("código");
    expect(issued.kind).toBe("reply");
    if (issued.kind !== "reply") return;
    expect(issued.messages[0]).toEqual({
      text: expect.stringContaining("654321"),
      auditContent: "[código de verificação enviado ao WhatsApp cadastrado]",
      destination: "+5511988887777",
    });
    expect(issued.messages[1].destination).toBeUndefined();
    expect(world.history).not.toContain(issued.messages[0].text);
    world.checkout = {
      status: 200,
      body: { status: "CREATED", paymentUrl: "https://www.asaas.com/i/x" },
    };
    expect(texts(await world.say("654321"))).toContain("https://www.asaas.com/i/x");
  });

  it("pelo número cadastrado nada pede PIN nem código: paga direto e cria PIN novo sem código", async () => {
    world.phoneHasAccount = true;
    await startWhatsAppChatRegistration(world.deps, CONVERSATION);
    await world.say("1");
    world.checkout = {
      status: 200,
      body: { status: "CREATED", paymentUrl: "https://www.asaas.com/i/y" },
    };
    expect(texts(await world.say("sim"))).toContain("https://www.asaas.com/i/y");
    const reset = texts(await world.say("esqueci meu pin"));
    expect(reset).toContain("não preciso de código");
    expect(reset).toContain("Crie um PIN novo");
    await world.say("7395");
    expect(texts(await world.say("7395"))).toContain("PIN alterado");
    expect(world.resets).toBe(1);
    expect(world.calls.map((call) => call.fn)).not.toContain("eva_whatsapp_chat_otp_issue");
    expect(world.calls.map((call) => call.fn)).not.toContain("eva_whatsapp_chat_pin_verify");
  });

  it("empresa com 5 ou mais vidas vai para um consultor", async () => {
    world.phoneHasAccount = true;
    await startWhatsAppChatRegistration(world.deps, CONVERSATION);
    expect(texts(await world.say("é para minha empresa"))).toContain("Quantas pessoas");
    const result = await world.say("12");
    expect(result).toMatchObject({ kind: "reply", handoff: true });
    expect(texts(result)).toContain("consultor");
    expect(world.session?.status).toBe("HUMAN");
  });

  it("atendente a qualquer momento; plano já ativo é avisado pela resposta do portal", async () => {
    world.phoneHasAccount = true;
    await startWhatsAppChatRegistration(world.deps, CONVERSATION);
    await world.say("1");
    world.checkout = {
      status: 409,
      body: { error: { code: "patient_plan_existing_coverage", message: "x" } },
    };
    expect(texts(await world.say("sim"))).toContain("já tem um plano MobiMedical ativo");
    const human = await world.say("quero falar com um atendente");
    expect(human).toMatchObject({ kind: "reply", handoff: true });
  });

  it("fora de um passo, a conversa segue com a IA e o CPF lacrado volta para o pronto atendimento", async () => {
    world.sealed.set("x1", { kind: "CPF", value: HOLDER_CPF });
    const result = await runWhatsAppChatTurn(world.deps, {
      conversationId: CONVERSATION,
      messageId: "x1",
      text: "[CPF recebido]",
    });
    expect(result).toEqual({ kind: "pass", enabled: true, unusedSealedCpf: HOLDER_CPF });
  });

  it("flag desligada: nada acontece", async () => {
    const deps: ChatDeps = {
      ...world.deps,
      rpc: async () => ({ data: { enabled: false }, error: null }),
    };
    expect(
      await runWhatsAppChatTurn(deps, { conversationId: CONVERSATION, messageId: "m", text: "oi" }),
    ).toEqual({ kind: "pass", enabled: false, unusedSealedCpf: null });
    expect(await startWhatsAppChatRegistration(deps, CONVERSATION)).toBeNull();
  });

  it("regras do PIN, data e textos de retomada", () => {
    for (const pin of ["1111", "1234", "4321", "1212", "1122", "1221", "1990", "2580"])
      expect(isTrivialPin(pin)).toBe(true);
    expect(isTrivialPin("4821")).toBe(false);
    expect(parseBirthDate("25/03/1985", new Date("2026-10-26T12:00:00Z"))).toEqual({
      iso: "1985-03-25",
      age: 41,
    });
    expect(parseBirthDate("29/02/2023")).toBeNull();
    const links = world.deps.links;
    expect(followupText("RESUME", "ASK_CPF", links)).toContain(
      "cadastro na MobiMedical ficou pela metade",
    );
    expect(followupText("RESUME", "ASK_CONSENT", links)).toContain("AUTORIZO");
    expect(followupText("WELCOME", "PAID", links)).toContain("Pagamento confirmado");
    expect(followupText("RESUME", "MENU", links)).toBeNull();
  });
});

describe("aceite pelo chat com fidelidade e multa (flag eva.chat_aceite_fidelidade)", () => {
  async function acceptConsent(fidelityFlag: boolean) {
    world.fidelityFlag = fidelityFlag;
    await registerUntilPin();
    const consent = texts(await world.say("não"));
    await world.say("Autorizo");
    return { consent, sha: world.consentSha };
  }

  it("flag desligada: texto e hash de sempre, sem citar fidelidade nem multa", async () => {
    const { consent, sha } = await acceptConsent(false);
    expect(consent).toBe(consentText(world.deps.links));
    expect(consent).not.toMatch(/fidelidade|12 meses|multa/i);
    expect(sha).toBe(await world.deps.sha256Hex(consentText(world.deps.links)));
  });

  it("flag ligada: cita fidelidade de 12 meses e multa de 30% e grava o hash do texto novo", async () => {
    const { consent, sha } = await acceptConsent(true);
    expect(consent).toBe(consentText(world.deps.links, true));
    expect(consent).toContain("Fidelidade de 12 meses");
    expect(consent).toContain("30% da mensalidade");
    expect(consent).toContain("R$ 83,79");
    expect(consent).toContain("Responda AUTORIZO para continuar.");
    const hashNew = await world.deps.sha256Hex(consentText(world.deps.links, true));
    const hashOld = await world.deps.sha256Hex(consentText(world.deps.links));
    expect(hashNew).not.toBe(hashOld);
    expect(sha).toBe(hashNew);
  });

  it("flag ligada: o lembrete no meio do passo e a retomada mostram o mesmo texto novo", async () => {
    world.fidelityFlag = true;
    await registerUntilPin();
    await world.say("não");
    const again = await world.say("oi?");
    const shown = again.kind === "llm" ? again.reminder : texts(again);
    expect(shown).toContain("Fidelidade de 12 meses");
  });

  it("erro ao ler a flag mantém o texto de sempre", async () => {
    await registerUntilPin();
    const deps: ChatDeps = {
      ...world.deps,
      rpc: async (fn, args) =>
        fn === "eva_whatsapp_chat_aceite_fidelidade"
          ? { data: null, error: { code: "exception" } }
          : world.deps.rpc(fn, args),
    };
    const result = await runWhatsAppChatTurn(deps, {
      conversationId: CONVERSATION,
      messageId: "m-fid",
      text: "não",
    });
    expect(texts(result)).toBe(consentText(world.deps.links));
  });
});
