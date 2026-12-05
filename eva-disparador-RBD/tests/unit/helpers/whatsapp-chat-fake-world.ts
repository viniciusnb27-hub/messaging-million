// Banco falso da C1 (cópia do fakeWorld de whatsapp-chat-registration-flow.test.ts, que não o exporta).
// Usado pelo teste da compra completa pelo chat. Troque por import quando a C1 exportar o helper.
import { createHmac } from "node:crypto";
import {
  expectedSensitiveKind,
  runWhatsAppChatTurn,
  type ChatDeps,
  type ChatSessionView,
  type ChatTurnResult,
} from "../../../supabase/functions/_shared/whatsapp-chat-registration";
import {
  classifySensitiveInbound,
  isValidCpf,
} from "../../../supabase/functions/_shared/whatsapp-chat-sensitive";

export const CONVERSATION = "c0000000-0000-4000-8000-0000000000c1";
export const HOLDER_CPF = "52998224725";
export const DEPENDENT_CPF = "11144477735";
export const PIN = "4821";
export const BIRTH = "14/07/1983";
export const secretOf = (pin: string) =>
  createHmac("sha256", "pepper-de-teste").update(pin).digest("hex");

type Call = { fn: string; args: Record<string, unknown> };

export function fakeWorld() {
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
    existingCpf: null as null | { samePhone: boolean },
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
        return ok(false);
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
          if (w.existingCpf) {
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
        if (typeof patch.consentTextSha256 === "string") s.consentAccepted = true;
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

export const chatTexts = (result: ChatTurnResult) =>
  result.kind === "reply" ? result.messages.map((message) => message.text).join("\n") : "";
