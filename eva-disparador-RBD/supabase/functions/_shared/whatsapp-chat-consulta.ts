// Consulta pelo WhatsApp, passos determinados (frente C2 v2), sobre o cadastro do chat (C1).
// Tudo pelo mesmo backend do portal, com a sessão nativa que a C1 abre (withNativeSession):
//   * "quero uma consulta": pronto atendimento por vídeo. Plano pago ou degustação passa pela
//     preparação paga/teste do portal e pela Edge eva-clinic-emergency-session; o link da vídeo vem
//     dela. Dependente coberto usa a mesma Edge com o escopo do dependente.
//   * "quero agendar com especialista": catálogo da LSX, pedido de consulta, preço da tabela única
//     (assinante com desconto), PIX pela Edge eva-patient-plan-checkout e confirmação na LSX pela
//     Edge eva-clinic-appointment depois do pagamento.
// Sem IA, sem CPF ou PIN no estado. A conta e o número seguro vêm da C1 (titular ou PIN).
import {
  asObject,
  normalizeAnswer,
  promptFor,
  registerAfterPinHook,
  reply,
  rpcObject,
  save,
  withNativeSession,
  type ChatDeps,
  type ChatTurnResult,
  type Ctx,
  type PortalAuth,
} from "./whatsapp-chat-registration.ts";
import { normalizeSlots, normalizeSpecialties } from "./clinic-catalog.ts";
import {
  detectConsultaIntent,
  detectDependenteIntent,
  detectRetornoIntent,
  RETORNO_COPY,
  type ConsultaIntent,
} from "./whatsapp-consulta.ts";
import { isValidCpf, onlyDigits } from "./whatsapp-chat-sensitive.ts";

type FlowIntent = Exclude<ConsultaIntent, null> | "dependente";

type Scope = {
  empresaId: string;
  productId: string;
  clientId: string;
  dependents: { clientId: string; firstName: string }[];
};

type Option = { id: string; label: string };
type StateView = {
  active: boolean;
  step?: string;
  beneficiaryClientId?: string | null;
  requestId?: string | null;
  data?: Record<string, unknown>;
};

const HUMAN_HINT = "\n\nSe preferir, responda ATENDENTE para falar com uma pessoa.";
const NO_FLOW = "Não consegui continuar agora. Tente de novo em alguns minutos." + HUMAN_HINT;
const MAX_LIST = 10;

const isCancel = (a: string) => /^(cancelar|cancela|desistir|desisto|parar|sair)$/.test(a);
const isYes = (a: string) =>
  /^(sim|s|pode|ok|confirmo|confirmar|confirma|isso|bora|vamos)\b/.test(a);
const isNo = (a: string) => /^(nao|n|deixa|depois)\b/.test(a);
const isHuman = (a: string) => /\b(atendente|humano|falar com (uma )?pessoa)\b/.test(a);
const isPaidSignal = (a: string) => /\b(paguei|pago|pronto|feito|confirmar pagamento)\b/.test(a);
const isLinkAgain = (a: string) => /\b(link|pix|copia e cola|de novo)\b/.test(a);

function uuidFrom(deps: ChatDeps): string {
  const hex = deps.randomHex(16);
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-4${hex.slice(13, 16)}-8${hex.slice(17, 20)}-${hex.slice(20, 32)}`;
}

function money(cents: number): string {
  return `R$ ${(cents / 100).toFixed(2).replace(".", ",")}`;
}

function formatDay(iso: string): string {
  const [year, month, day] = iso.split("-").map(Number);
  const weekday = ["domingo", "segunda", "terça", "quarta", "quinta", "sexta", "sábado"][
    new Date(Date.UTC(year, month - 1, day)).getUTCDay()
  ];
  return `${String(day).padStart(2, "0")}/${String(month).padStart(2, "0")} (${weekday})`;
}

function numbered(options: Option[]): string {
  return options.map((option, index) => `${index + 1}. ${option.label}`).join("\n");
}

function pick(answer: string, options: Option[]): Option | null {
  const number = /^(\d{1,2})\b/.exec(answer);
  if (number) return options[Number(number[1]) - 1] ?? null;
  if (answer.length < 3) return null;
  const hits = options.filter((option) => normalizeAnswer(option.label).includes(answer));
  return hits.length === 1 ? hits[0] : null;
}

async function setState(
  ctx: Ctx,
  step: string,
  extra: {
    beneficiary?: string | null;
    requestId?: string | null;
    data?: Record<string, unknown>;
  } = {},
) {
  const { data } = await ctx.deps.rpc("eva_whatsapp_consulta_state_set", {
    p_conversation_id: ctx.conversationId,
    p_step: step,
    p_beneficiary: extra.beneficiary ?? null,
    p_request_id: extra.requestId ?? null,
    p_data: extra.data ?? {},
  });
  return data === true;
}

const clearState = (ctx: Ctx) =>
  ctx.deps.rpc("eva_whatsapp_consulta_state_clear", { p_conversation_id: ctx.conversationId });

const event = (ctx: Ctx, name: string, payload: Record<string, unknown> = {}) =>
  ctx.deps
    .rpc(
      name.startsWith("whatsapp.dependente.")
        ? "eva_whatsapp_dependente_event"
        : "eva_whatsapp_consulta_event",
      {
        p_conversation_id: ctx.conversationId,
        p_event: name,
        ...(name.startsWith("whatsapp.dependente.") ? {} : { p_payload: payload }),
      },
    )
    .catch(() => undefined);

async function loadScope(
  ctx: Ctx,
): Promise<{ ok: true; scope: Scope } | { ok: false; outcome: string }> {
  const value = await rpcObject(ctx.deps, "eva_whatsapp_consulta_scope", {
    p_conversation_id: ctx.conversationId,
  });
  if (
    value?.outcome !== "READY" ||
    typeof value.empresaId !== "string" ||
    typeof value.productId !== "string" ||
    typeof value.clientId !== "string"
  )
    return {
      ok: false,
      outcome: typeof value?.outcome === "string" ? value.outcome : "UNAVAILABLE",
    };
  const dependents = (Array.isArray(value.dependents) ? value.dependents : [])
    .map(asObject)
    .filter((row): row is Record<string, unknown> => Boolean(row))
    .filter((row) => typeof row.clientId === "string")
    .map((row) => ({
      clientId: row.clientId as string,
      firstName: typeof row.firstName === "string" && row.firstName ? row.firstName : "Dependente",
    }));
  return {
    ok: true,
    scope: {
      empresaId: value.empresaId,
      productId: value.productId,
      clientId: value.clientId,
      dependents,
    },
  };
}

function errorCode(body: unknown): string {
  const error = asObject(asObject(body)?.error);
  return typeof error?.code === "string" ? error.code : "";
}

function safeHttps(value: unknown): value is string {
  if (typeof value !== "string") return false;
  try {
    const url = new URL(value);
    return url.protocol === "https:" && !url.username && !url.password && !url.hash;
  } catch {
    return false;
  }
}

/* ── Pronto atendimento por vídeo ─────────────────────────────────────────────────────────── */

type VideoOutcome =
  | { kind: "link"; url: string }
  | { kind: "pending" }
  | { kind: "no_coverage" }
  | { kind: "failed" };

async function openVideo(ctx: Ctx, scope: Scope, beneficiary: string): Promise<VideoOutcome> {
  const { deps } = ctx;
  const own = beneficiary === scope.clientId;
  const session = async (auth: PortalAuth, extra: Record<string, unknown>) => {
    const res = await deps.callPortalEdge(
      "eva-clinic-emergency-session",
      {
        empresa_id: scope.empresaId,
        product_id: scope.productId,
        beneficiary_client_id: beneficiary,
        idempotency_key: uuidFrom(deps),
        ...extra,
      },
      auth,
    );
    const body = asObject(res.body);
    if (
      res.status < 300 &&
      body?.ok === true &&
      body.status === "ACTIVE" &&
      safeHttps(body.sessionUrl)
    )
      return { kind: "link", url: body.sessionUrl } as const;
    if (body?.status === "IN_PROGRESS" || body?.status === "UNKNOWN")
      return { kind: "pending" } as const;
    if (errorCode(body) === "clinic_benefit_unavailable") return { kind: "no_coverage" } as const;
    deps.log("whatsapp_consulta_video_refused", { http_status: res.status, code: errorCode(body) });
    return { kind: "failed" } as const;
  };

  const result = await withNativeSession(ctx, async (auth): Promise<VideoOutcome> => {
    // Dependente coberto: a Edge confere o vínculo do titular com o dependente.
    if (!own) return session(auth, {});
    // Titular: a mesma ordem do portal. Plano pago ou degustação com cobertura, depois o teste grátis.
    const paid = await deps.callPortalRpc(
      "eva_patient_clinic_paid_prepare",
      { p_consent_accepted: true },
      auth,
    );
    const prepared = asObject(paid.data);
    if (!paid.error && typeof prepared?.syncId === "string") {
      if (prepared.status === "IN_PROGRESS") return { kind: "pending" };
      return session(auth, {
        financial_provisioning_id: prepared.syncId,
        ...(prepared.status === "UNKNOWN" ? { reconcile_financial: true } : {}),
      });
    }
    const trial = await deps.callPortalRpc(
      "eva_patient_clinic_trial_prepare",
      { p_consent_accepted: true },
      auth,
    );
    const trialPrepared = asObject(trial.data);
    if (!trial.error && typeof trialPrepared?.trialId === "string") {
      if (trialPrepared.status === "IN_PROGRESS") return { kind: "pending" };
      return session(auth, {
        trial_provisioning_id: trialPrepared.trialId,
        ...(trialPrepared.status === "UNKNOWN" ? { reconcile_trial: true } : {}),
      });
    }
    // Degustação já concedida no cadastro (ou sessão ainda aberta): pedido simples da Edge.
    return session(auth, {});
  });
  return result.ok ? result.value : { kind: "failed" };
}

async function videoReply(ctx: Ctx, scope: Scope, beneficiary: string, label: string | null) {
  const outcome = await openVideo(ctx, scope, beneficiary);
  if (outcome.kind === "link") {
    await clearState(ctx);
    await event(ctx, "whatsapp.consulta.video_enviada", {
      kind: beneficiary === scope.clientId ? "titular" : "dependente",
    });
    return reply(
      `${label ? `Pronto! Segue o link da videochamada de ${label}:` : "Pronto! Segue o link da sua videochamada com o médico:"}\n${outcome.url}`,
      "O link é pessoal. Se precisar dele de novo, é só pedir aqui.",
    );
  }
  if (outcome.kind === "pending")
    return reply(
      'Estou preparando o seu atendimento. Em instantes responda "quero uma consulta" de novo para receber o link.',
    );
  if (outcome.kind === "no_coverage") {
    await clearState(ctx);
    await event(ctx, "whatsapp.consulta.sem_cobertura", { decision: "PAGA" });
    return reply(
      "No momento não há consulta de pronto atendimento incluída para você. Quer agendar uma consulta com especialista? Responda ESPECIALISTA. Para conhecer ou mudar de plano, responda PLANO." +
        HUMAN_HINT,
    );
  }
  return reply(NO_FLOW);
}

/* ── Consulta com especialista (agendada e paga) ──────────────────────────────────────────── */

async function catalog(
  ctx: Ctx,
  scope: Scope,
  beneficiary: string,
  action: "specialties" | "business_days" | "available_times",
  filters: Record<string, string> = {},
): Promise<unknown[] | null> {
  const result = await withNativeSession(ctx, (auth) =>
    ctx.deps.callPortalEdge(
      "eva-clinic-catalog",
      {
        empresa_id: scope.empresaId,
        product_id: scope.productId,
        beneficiary_client_id: beneficiary,
        action,
        ...filters,
      },
      auth,
    ),
  );
  if (!result.ok) return null;
  const body = asObject(result.value.body);
  if (result.value.status >= 300 || body?.ok !== true || !Array.isArray(body.result)) return null;
  return body.result;
}

async function showSpecialties(
  ctx: Ctx,
  scope: Scope,
  beneficiary: string,
): Promise<ChatTurnResult> {
  const rows = await catalog(ctx, scope, beneficiary, "specialties");
  if (!rows)
    return reply(
      "Não consegui consultar a agenda agora. Tente de novo em alguns minutos." + HUMAN_HINT,
    );
  const specialties = normalizeSpecialties(rows);
  if (!specialties.length) return reply("Não há especialidades disponíveis agora." + HUMAN_HINT);
  const options: Option[] = specialties
    .slice(0, 40)
    .map((row) => ({ id: String(row.id), label: row.name }));
  await setState(ctx, "SPECIALTY", { beneficiary, data: { options } });
  const shown = options.slice(0, MAX_LIST);
  return reply(
    `Com qual especialidade você quer a consulta?\n${numbered(shown)}${options.length > shown.length ? "\nOu digite o nome da especialidade." : ""}\n\nA consulta com especialista é paga: R$ 149,90 (R$ 99,90 para quem tem plano). Psicologia e Nutrição: R$ 75,00 (R$ 49,90 para quem tem plano). Responda CANCELAR para sair.`,
  );
}

async function stepSpecialty(
  ctx: Ctx,
  scope: Scope,
  state: StateView,
  answer: string,
): Promise<ChatTurnResult> {
  const options = (Array.isArray(state.data?.options) ? state.data.options : []) as Option[];
  const chosen = pick(answer, options);
  const beneficiary = state.beneficiaryClientId ?? scope.clientId;
  if (!chosen)
    return reply(
      "Não entendi. Responda com o número ou o nome da especialidade, ou CANCELAR para sair.",
    );
  const rows = await catalog(ctx, scope, beneficiary, "business_days", { specialty: chosen.id });
  const days = rows ? normalizeSlots(rows).slice(0, 8) : [];
  if (!days.length)
    return reply(
      `Não há dias disponíveis para ${chosen.label} agora. Escolha outra especialidade ou responda CANCELAR.`,
    );
  const dayOptions: Option[] = days.map((day) => ({ id: day, label: formatDay(day) }));
  await setState(ctx, "DAY", {
    beneficiary,
    data: { specialtyId: chosen.id, specialtyName: chosen.label, options: dayOptions },
  });
  return reply(`Em qual dia, para ${chosen.label}?\n${numbered(dayOptions)}`);
}

async function stepDay(
  ctx: Ctx,
  scope: Scope,
  state: StateView,
  answer: string,
): Promise<ChatTurnResult> {
  const options = (Array.isArray(state.data?.options) ? state.data.options : []) as Option[];
  const chosen = pick(answer, options);
  const beneficiary = state.beneficiaryClientId ?? scope.clientId;
  const specialtyId = String(state.data?.specialtyId ?? "");
  if (!chosen) return reply("Responda com o número do dia, ou CANCELAR para sair.");
  const rows = await catalog(ctx, scope, beneficiary, "available_times", {
    specialty: specialtyId,
    date: chosen.id,
  });
  const times = rows ? normalizeSlots(rows).slice(0, MAX_LIST) : [];
  if (!times.length)
    return reply("Não há horários nesse dia. Escolha outro dia da lista ou responda CANCELAR.");
  const timeOptions: Option[] = times.map((time) => ({ id: time, label: time }));
  await setState(ctx, "TIME", {
    beneficiary,
    data: { ...state.data, date: chosen.id, options: timeOptions },
  });
  return reply(`Em qual horário, no dia ${chosen.label}?\n${numbered(timeOptions)}`);
}

async function stepTime(
  ctx: Ctx,
  scope: Scope,
  state: StateView,
  answer: string,
): Promise<ChatTurnResult> {
  const options = (Array.isArray(state.data?.options) ? state.data.options : []) as Option[];
  const chosen = pick(answer, options);
  const beneficiary = state.beneficiaryClientId ?? scope.clientId;
  if (!chosen) return reply("Responda com o número do horário, ou CANCELAR para sair.");
  const specialtyId = String(state.data?.specialtyId ?? "");
  const date = String(state.data?.date ?? "");
  const outcome = await withNativeSession(ctx, async (auth) => {
    const requested = await ctx.deps.callPortalRpc(
      "eva_clinic_appointment_request",
      {
        p_empresa_id: scope.empresaId,
        p_product_id: scope.productId,
        p_beneficiary_client_id: beneficiary,
        p_specialty: specialtyId,
        p_date: date,
        p_time: chosen.id,
        p_doctor: null,
        p_idempotency_key: uuidFrom(ctx.deps),
      },
      auth,
    );
    const requestId = asObject(asObject(requested.data)?.request)?.id;
    if (requested.error || typeof requestId !== "string") return { kind: "failed" } as const;
    // Confere a vaga na LSX e grava o nome da especialidade que define o preço.
    const recheck = await ctx.deps.callPortalEdge(
      "eva-clinic-appointment",
      { request_id: requestId, action: "recheck" },
      auth,
    );
    const recheckBody = asObject(recheck.body);
    if (recheck.status >= 300 || recheckBody?.status === "REJECTED")
      return { kind: "unavailable" } as const;
    const context = await ctx.deps.callPortalRpc(
      "eva_clinic_paid_consultation_context",
      { p_request_id: requestId },
      auth,
    );
    return { kind: "quoted", requestId, context: asObject(context.data) } as const;
  });
  if (!outcome.ok || outcome.value.kind === "failed") return reply(NO_FLOW);
  if (outcome.value.kind === "unavailable")
    return reply(
      "Esse horário acabou de ficar indisponível. Escolha outro da lista ou responda CANCELAR.",
    );
  const context = outcome.value.context;
  if (
    context?.enabled !== true ||
    context.quoted !== true ||
    typeof context.amountCents !== "number"
  ) {
    await clearState(ctx);
    return reply(
      "A consulta com especialista por aqui ainda não está liberada. Um atendente vai te ajudar." +
        HUMAN_HINT,
    );
  }
  // Sessão coberta pelo pacote (20261106160000): sem PIX, o crédito só sai quando a clínica confirma.
  if (context.credit === true) {
    await setState(ctx, "CONFIRM", {
      beneficiary,
      requestId: outcome.value.requestId,
      data: {
        credit: true,
        amountCents: 0,
        date,
        time: chosen.id,
        specialtyName: state.data?.specialtyName ?? "",
      },
    });
    return reply(
      `${String(state.data?.specialtyName ?? "Sessão")} em ${formatDay(date)} às ${chosen.id}.`,
      "Essa sessão usa 1 crédito do seu pacote, sem PIX. Posso confirmar? Responda SIM ou CANCELAR.",
    );
  }
  if (context.payable !== true) {
    await clearState(ctx);
    return reply(
      "A consulta com especialista é para quem tem plano ativo. Responda PLANO para conhecer os planos, ou ATENDENTE para falar com uma pessoa.",
    );
  }
  const amountCents = context.amountCents;
  await setState(ctx, "CONFIRM", {
    beneficiary,
    requestId: outcome.value.requestId,
    data: { amountCents, date, time: chosen.id, specialtyName: state.data?.specialtyName ?? "" },
  });
  return reply(
    `${String(state.data?.specialtyName ?? "Consulta")} em ${formatDay(date)} às ${chosen.id}.`,
    `Valor: ${money(amountCents)}${context.subscriber === true ? " (preço de assinante)" : ""}. Pago por PIX agora, a consulta é confirmada na hora.`,
    "Posso gerar o PIX? Responda SIM ou CANCELAR.",
  );
}

async function pay(ctx: Ctx, state: StateView): Promise<ChatTurnResult> {
  const requestId = state.requestId;
  const amountCents = Number(state.data?.amountCents);
  if (!requestId || !Number.isFinite(amountCents)) {
    await clearState(ctx);
    return reply(NO_FLOW);
  }
  const key = (
    await ctx.deps.sha256Hex(`eva:whatsapp-consulta:pay:${requestId}:${amountCents}`)
  ).slice(0, 48);
  const result = await withNativeSession(ctx, (auth) =>
    ctx.deps.callPortalEdge(
      "eva-patient-plan-checkout",
      { consultation_request_id: requestId, expected_cents: amountCents, idempotency_key: key },
      auth,
    ),
  );
  if (!result.ok) return reply(NO_FLOW);
  const body = asObject(result.value.body);
  if (result.value.status < 300 && body?.status === "CREATED" && safeHttps(body.paymentUrl)) {
    await setState(ctx, "AWAITING_PIX", {
      beneficiary: state.beneficiaryClientId ?? null,
      requestId,
      data: state.data ?? {},
    });
    await event(ctx, "whatsapp.consulta.especialista_pix", {
      amountCents,
      subscriber: asObject(body)?.subscriber === true,
    });
    const copyPaste = asObject(body.pix)?.copyPaste;
    return reply(
      `Aqui está o PIX da consulta (${money(amountCents)}):\n${body.paymentUrl}`,
      ...(typeof copyPaste === "string" ? ["PIX copia e cola:", copyPaste] : []),
      "Depois de pagar, responda PAGUEI que eu confirmo a sua consulta. Se precisar do link de novo, responda LINK.",
    );
  }
  const code = errorCode(body);
  if (code === "patient_consultation_quote_changed") {
    await clearState(ctx);
    return reply("O valor da consulta mudou. Vamos recomeçar: responda ESPECIALISTA.");
  }
  if (body?.status === "DRAFT_PREPARED")
    return reply(
      "O pagamento por aqui ainda não está liberado: um atendente vai te enviar o link de pagamento.",
    );
  return reply("Não consegui gerar o PIX agora. Responda LINK para tentar de novo." + HUMAN_HINT);
}

async function confirmAfterPayment(ctx: Ctx, state: StateView): Promise<ChatTurnResult> {
  const requestId = state.requestId;
  if (!requestId) {
    await clearState(ctx);
    return reply(NO_FLOW);
  }
  const credit = state.data?.credit === true;
  const result = await withNativeSession(ctx, async (auth) => {
    const context = await ctx.deps.callPortalRpc(
      "eva_clinic_paid_consultation_context",
      { p_request_id: requestId },
      auth,
    );
    const consultation = asObject(asObject(context.data)?.consultation);
    if (consultation?.status !== "PAID")
      return { paid: false, url: consultation?.paymentUrl } as const;
    const commit = await ctx.deps.callPortalEdge(
      "eva-clinic-appointment",
      { request_id: requestId, action: "commit" },
      auth,
    );
    return { paid: true, commit: asObject(commit.body), http: commit.status } as const;
  });
  if (!result.ok) return reply(NO_FLOW);
  if (!result.value.paid && credit) {
    await clearState(ctx);
    return reply(
      "O crédito do pacote não está mais disponível para esse horário. Responda ESPECIALISTA para escolher de novo.",
    );
  }
  if (!result.value.paid)
    return reply(
      "Ainda não recebi a confirmação do pagamento. Pode levar alguns instantes: responda PAGUEI de novo em um minuto." +
        (safeHttps(result.value.url) ? `\n${result.value.url}` : ""),
    );
  const status = result.value.commit?.status;
  if (status === "CONFIRMED") {
    await clearState(ctx);
    await event(ctx, "whatsapp.consulta.especialista_confirmada", {});
    const date = String(state.data?.date ?? "");
    return reply(
      `${credit ? "Sessão" : "Pagamento confirmado e consulta"} marcada! ${String(state.data?.specialtyName ?? "")} em ${date ? formatDay(date) : "data combinada"} às ${String(state.data?.time ?? "")}.`,
      "Eu te lembro antes do horário. Para a videochamada, é só pedir o link por aqui na hora da consulta.",
    );
  }
  if (status === "UNKNOWN" || status === "COMMIT_PENDING")
    return reply(
      (credit
        ? "Estou confirmando sua sessão com a clínica. O crédito só é gasto quando ela confirmar: um atendente vai te avisar em breve."
        : "Recebi o pagamento e estou confirmando sua consulta. Não precisa pagar de novo: um atendente vai te avisar em breve.") +
        HUMAN_HINT,
    );
  await clearState(ctx);
  return reply(
    (credit
      ? "Não consegui confirmar esse horário. Seu crédito segue no saldo: responda ESPECIALISTA para escolher outro."
      : "Recebi o pagamento, mas não consegui confirmar esse horário. Um atendente vai te ajudar a remarcar ou devolver o valor.") +
      HUMAN_HINT,
  );
}

/* ── Condução da conversa ─────────────────────────────────────────────────────────────────── */

async function beginForIntent(
  ctx: Ctx,
  scope: Scope,
  intent: Exclude<ConsultaIntent, null | "reenviar">,
  beneficiary: string,
  label: string | null,
) {
  if (intent === "especialista") return showSpecialties(ctx, scope, beneficiary);
  return videoReply(ctx, scope, beneficiary, label);
}

async function start(ctx: Ctx, intent: FlowIntent): Promise<ChatTurnResult | null> {
  // Reenvio é tratado pela RPC de reenvio do pedido simples (link da sessão já aberta).
  const effective: Exclude<FlowIntent, "reenviar"> = intent === "reenviar" ? "pedir" : intent;
  const saved = await save(ctx, { flow: "MENU", step: "MENU", useExistingAccount: true });
  const session = saved.session;
  // Sem conta com este celular: segue a venda e o cadastro (C1), sem texto novo daqui.
  if (!session || !session.registered) return null;
  if (!session.authorized) {
    if (session.pinLocked)
      return reply(
        "Por segurança, a conta está bloqueada. Responda ATENDENTE para falar com uma pessoa.",
      );
    await setState(ctx, "AFTER_PIN", { data: { intent: effective } });
    await save(ctx, {
      flow: "PIN_VERIFY",
      step: "PIN_VERIFY",
      returnStep: "CONSULTA",
      invalidCount: 0,
    });
    return reply(promptFor("PIN_VERIFY", session, ctx.deps.links));
  }
  const loaded = await loadScope(ctx);
  if (!loaded.ok) return null;
  const { scope } = loaded;
  if (effective === "dependente") return dependenteStart(ctx);
  if (scope.dependents.length) {
    const options: Option[] = [
      { id: scope.clientId, label: "Para mim" },
      ...scope.dependents.map((dependent) => ({
        id: dependent.clientId,
        label: dependent.firstName,
      })),
    ];
    await setState(ctx, "PICK_BENEFICIARY", { data: { intent: effective, options } });
    return reply(`A consulta é para quem?\n${numbered(options)}`);
  }
  return beginForIntent(ctx, scope, effective, scope.clientId, null);
}

/* ── Incluir dependente (F11, flag eva.whatsapp_dependente_chat) ─────────────────────────────── */

const DEP_PROMPT =
  "Para incluir o dependente, envie numa única mensagem o CPF e o celular com DDD dele. O celular só vira número seguro quando ele mesmo confirmar o próprio código. Ele usa a cobertura do seu plano; não há consulta grátis de degustação para dependente." +
  HUMAN_HINT;

function parsePhone(text: string): string | null {
  const digits = onlyDigits(text.replace(/\[[^\]]*\]/g, " "));
  const local = digits.length >= 12 && digits.startsWith("55") ? digits.slice(2) : digits;
  return local.length === 10 || local.length === 11 ? local : null;
}

async function dependenteStart(ctx: Ctx): Promise<ChatTurnResult | null> {
  const vagas = await rpcObject(ctx.deps, "eva_whatsapp_dependente_vagas", {
    p_conversation_id: ctx.conversationId,
  });
  switch (vagas?.outcome) {
    case "READY":
      await setState(ctx, "DEP_DATA", { data: { attempts: 0 } });
      return reply(`Você tem ${String(vagas.freeSlots)} vaga(s) livre(s) no plano.`, DEP_PROMPT);
    case "NO_PLAN":
      await event(ctx, "whatsapp.dependente.sem_plano");
      return reply(
        "Incluir dependente é para quem tem plano pago ativo. A consulta grátis de degustação não inclui dependentes. Responda PLANO para conhecer os planos." +
          HUMAN_HINT,
      );
    case "FULL":
      await event(ctx, "whatsapp.dependente.sem_vaga");
      return reply(
        "Seu plano já está com todas as vagas de dependente ocupadas. Para aumentar o plano, responda ATENDENTE.",
      );
    default:
      // DESLIGADO, sem sessão ou não autorizado: segue o fluxo normal.
      return null;
  }
}

const DEP_ERRORS: Record<string, string> = {
  patient_plan_slot_identity_conflict:
    "Esse CPF já faz parte de outro plano ativo, por isso não posso incluir.",
  patient_plan_slot_capacity_or_identity_invalid:
    "Não consegui incluir: o CPF é o seu ou o plano não tem mais vaga.",
  patient_plan_slot_payment_required:
    "O plano ainda não está pago, então não consigo incluir dependentes agora.",
  patient_plan_slot_already_claimed: "Essa vaga acabou de ser ocupada. Envie os dados de novo.",
};

async function stepDependente(ctx: Ctx, state: StateView): Promise<ChatTurnResult> {
  const cpf = ctx.sealed?.kind === "CPF" ? onlyDigits(ctx.sealed.value) : null;
  const phone = parsePhone(ctx.text);
  const attempts = Number(state.data?.attempts ?? 0);
  if (!cpf || !phone || !isValidCpf(cpf)) {
    if (attempts >= 2) {
      await clearState(ctx);
      return reply("Não consegui validar os dados do dependente." + HUMAN_HINT);
    }
    await setState(ctx, "DEP_DATA", { data: { attempts: attempts + 1 } });
    return reply(
      !cpf || !isValidCpf(cpf)
        ? "Não achei um CPF válido na mensagem."
        : "Faltou o celular com DDD do dependente.",
      DEP_PROMPT,
    );
  }
  // Vaga e contrato são relidos agora: nunca confiar no que foi mostrado antes.
  const vagas = await rpcObject(ctx.deps, "eva_whatsapp_dependente_vagas", {
    p_conversation_id: ctx.conversationId,
  });
  if (vagas?.outcome !== "READY" || typeof vagas.contractId !== "string") {
    await clearState(ctx);
    if (vagas?.outcome === "FULL") {
      await event(ctx, "whatsapp.dependente.sem_vaga");
      return reply("Seu plano já está com todas as vagas de dependente ocupadas.");
    }
    return reply(NO_FLOW);
  }
  const contractId = vagas.contractId;
  const slotNo = Number(vagas.slotNo);
  const key = (
    await ctx.deps.sha256Hex(`eva:whatsapp-dependente:${contractId}:${slotNo}:${cpf}`)
  ).slice(0, 48);
  const result = await withNativeSession(ctx, (auth) =>
    ctx.deps.callPortalRpc(
      "eva_patient_plan_dependent_slot_assign",
      {
        p_contract_id: contractId,
        p_slot_no: slotNo,
        p_cpf: cpf,
        p_idempotency_key: key,
        p_phone: phone,
      },
      auth,
    ),
  );
  if (!result.ok) return reply(NO_FLOW);
  const error = result.value.error;
  if (error) {
    const known = DEP_ERRORS[String(error.message ?? "")];
    if (known) {
      await clearState(ctx);
      return reply(known + HUMAN_HINT);
    }
    if (/^patient_dependent_/.test(String(error.message ?? ""))) {
      return reply("O celular informado não é válido para o dependente. Envie os dados de novo.");
    }
    if (error.message === "patient_plan_slot_invalid")
      return reply("O CPF não é válido. Envie os dados de novo.");
    ctx.deps.log("whatsapp_dependente_assign_failed", { code: error.code ?? null });
    await clearState(ctx);
    return reply(NO_FLOW);
  }
  await clearState(ctx);
  await event(ctx, "whatsapp.dependente.incluido");
  const left = Math.max(0, Number(vagas.freeSlots) - 1);
  return reply(
    `Pronto! O dependente foi incluído no plano. Vagas livres: ${left}.`,
    "Peça para ele mandar um oi por este WhatsApp, do celular que você informou, para ativar o acesso. Ele usa a cobertura do seu plano.",
  );
}

async function retornoReply(ctx: Ctx): Promise<ChatTurnResult | null> {
  const info = await rpcObject(ctx.deps, "eva_whatsapp_retorno_info", {
    p_conversation_id: ctx.conversationId,
  });
  return info?.enabled === true ? reply(RETORNO_COPY) : null;
}

/**
 * One inbound message of the consultation flow. Returns null when the message is not part of
 * it (the normal flow answers) and a reply when the flow handled it.
 */
export async function runConsultaTurn(
  deps: ChatDeps,
  /** sealedCpf: o CPF lacrado desta mensagem (chatTurn.unusedSealedCpf do cadastro), se houver. */
  input: { conversationId: string; text: string; sealedCpf?: string | null },
): Promise<ChatTurnResult | null> {
  const answer = normalizeAnswer(input.text);
  const ctx: Ctx = {
    deps,
    conversationId: input.conversationId,
    sealed: input.sealedCpf ? { kind: "CPF", value: input.sealedCpf } : null,
    text: input.text,
    answer,
    phoneHasAccount: true,
  };
  const state = (await rpcObject(deps, "eva_whatsapp_consulta_state_get", {
    p_conversation_id: input.conversationId,
  })) as StateView | null;
  const intent = detectConsultaIntent(input.text);
  const wantsDependent = detectDependenteIntent(input.text);
  if (!state?.active) {
    // Retorno: quem agenda é a LSX; a EVA só avisa (flag eva.clinic_retorno_lembrete).
    if (detectRetornoIntent(input.text)) return retornoReply(ctx);
    if (wantsDependent) return start(ctx, "dependente");
    return intent && intent !== "reenviar" ? start(ctx, intent) : null;
  }

  if (isCancel(answer)) {
    await clearState(ctx);
    return reply("Tudo bem, cancelei. Quando quiser, é só pedir uma consulta por aqui.");
  }
  if (isHuman(answer)) {
    await clearState(ctx);
    return {
      kind: "reply",
      messages: [{ text: "Certo, vou chamar uma pessoa da equipe para te ajudar." }],
      handoff: true,
    };
  }
  // Pedido novo no meio de um passo recomeça o fluxo.
  const locked = ["AWAITING_PIX", "CONFIRM", "DEP_DATA"].includes(String(state.step));
  if (!locked && detectRetornoIntent(input.text)) {
    // Retorno no meio de outro passo: quem agenda é a LSX, então o passo atual é encerrado.
    const returned = await retornoReply(ctx);
    if (returned) {
      await clearState(ctx);
      return returned;
    }
  }
  if (wantsDependent && !locked) return start(ctx, "dependente");
  if (intent && intent !== "reenviar" && !locked) return start(ctx, intent);

  const loaded = await loadScope(ctx);
  if (!loaded.ok) {
    await clearState(ctx);
    return null;
  }
  const { scope } = loaded;
  switch (state.step) {
    case "PICK_BENEFICIARY": {
      const options = (Array.isArray(state.data?.options) ? state.data.options : []) as Option[];
      const chosen = pick(answer, options);
      if (!chosen)
        return reply(`Responda com o número de quem vai ser atendido:\n${numbered(options)}`);
      const wanted = state.data?.intent === "especialista" ? "especialista" : "pedir";
      const isOwn = chosen.id === scope.clientId;
      if (!isOwn) await event(ctx, "whatsapp.consulta.dependente", { kind: wanted });
      return beginForIntent(ctx, scope, wanted, chosen.id, isOwn ? null : chosen.label);
    }
    case "DEP_DATA":
      return stepDependente(ctx, state);
    case "SPECIALTY":
      return stepSpecialty(ctx, scope, state, answer);
    case "DAY":
      return stepDay(ctx, scope, state, answer);
    case "TIME":
      return stepTime(ctx, scope, state, answer);
    case "CONFIRM":
      if (isYes(answer))
        return state.data?.credit === true ? confirmAfterPayment(ctx, state) : pay(ctx, state);
      if (isNo(answer)) {
        await clearState(ctx);
        return reply(
          state.data?.credit === true
            ? "Tudo bem, não usei o crédito. Quando quiser, responda ESPECIALISTA."
            : "Tudo bem, não gerei o PIX. Quando quiser, responda ESPECIALISTA.",
        );
      }
      return reply(
        state.data?.credit === true
          ? "Posso confirmar com 1 crédito do seu pacote? Responda SIM ou CANCELAR."
          : "Posso gerar o PIX? Responda SIM ou CANCELAR.",
      );
    case "AWAITING_PIX":
      if (isLinkAgain(answer) && !isPaidSignal(answer)) return pay(ctx, state);
      return confirmAfterPayment(ctx, state);
    default:
      await clearState(ctx);
      return null;
  }
}

// Depois de o PIN (ou o código) ser confirmado de outro número, a consulta pedida continua.
registerAfterPinHook("CONSULTA", async (ctx) => {
  const state = (await rpcObject(ctx.deps, "eva_whatsapp_consulta_state_get", {
    p_conversation_id: ctx.conversationId,
  })) as StateView | null;
  const intent: FlowIntent =
    state?.data?.intent === "especialista" || state?.data?.intent === "dependente"
      ? state.data.intent
      : "pedir";
  await clearState(ctx);
  return (await start(ctx, intent)) ?? reply("PIN confirmado. Em que posso ajudar?");
});
