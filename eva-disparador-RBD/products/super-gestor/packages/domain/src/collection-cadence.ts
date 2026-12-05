/**
 * Régua de cobrança automática para parcelas de venda e aluguel.
 *
 * Espelho em TypeScript das regras da migration
 * `supabase/migrations/202610170014_collection_cadence.sql`
 * (`app.collection_plan_status`, `app.collection_cadence_kind` e
 * `gestor.command_run_collection_cadence`). A tela usa este módulo para
 * validar e pré-visualizar a régua; os testes garantem a mesma semântica de
 * datas, fuso, idempotência e parada após pagamento.
 *
 * As mensalidades do plano (empresa de planos) ficam no fim do arquivo.
 */

export const COLLECTION_CADENCE_KINDS = ["INSTALLMENT", "WEEKLY_RENTAL"] as const;
export type CollectionCadenceKind = (typeof COLLECTION_CADENCE_KINDS)[number];

export const COLLECTION_STEP_ACTIONS = ["NOTIFY", "NOTIFY_AND_TASK", "MANUAL_REVIEW"] as const;
export type CollectionStepAction = (typeof COLLECTION_STEP_ACTIONS)[number];

export const COLLECTION_CHANNELS = ["WHATSAPP", "EMAIL"] as const;
export type CollectionChannel = (typeof COLLECTION_CHANNELS)[number];

export interface CollectionCadenceSettings {
  enabled: boolean;
  timezone: string;
  /** Primeira hora do envio, inclusiva (8 = 08:00). */
  sendWindowStartHour: number;
  /** Hora final, exclusiva (20 = até 19:59). */
  sendWindowEndHour: number;
  /** WhatsApp só sai com opt-in registrado (preferência com referência de consentimento). */
  requireWhatsappOptIn: boolean;
  /** Base pública do portal; o link da segunda via é `<base>/segunda-via`. */
  portalBaseUrl: string | null;
}

export interface CollectionCadenceStep {
  cadenceKind: CollectionCadenceKind;
  stepCode: string;
  /** Dias em relação ao vencimento: -3 = três dias antes, 7 = sete dias depois. */
  offsetDays: number;
  action: CollectionStepAction;
  channels: CollectionChannel[];
  templateCode: string | null;
  enabled: boolean;
  sortOrder: number;
}

export const DEFAULT_COLLECTION_SETTINGS: CollectionCadenceSettings = {
  enabled: true,
  timezone: "America/Sao_Paulo",
  sendWindowStartHour: 8,
  sendWindowEndHour: 20,
  requireWhatsappOptIn: true,
  portalBaseUrl: null,
};

const bothChannels: CollectionChannel[] = ["WHATSAPP", "EMAIL"];

/** Régua padrão do Celomar. Cada parceiro pode substituir pela tela. */
export const DEFAULT_COLLECTION_STEPS: readonly CollectionCadenceStep[] = [
  {
    cadenceKind: "INSTALLMENT",
    stepCode: "D_MINUS_3",
    offsetDays: -3,
    action: "NOTIFY",
    channels: bothChannels,
    templateCode: "COLLECTION_REMINDER_BEFORE_DUE",
    enabled: true,
    sortOrder: 1,
  },
  {
    cadenceKind: "INSTALLMENT",
    stepCode: "D_0",
    offsetDays: 0,
    action: "NOTIFY",
    channels: bothChannels,
    templateCode: "COLLECTION_DUE_TODAY",
    enabled: true,
    sortOrder: 2,
  },
  {
    cadenceKind: "INSTALLMENT",
    stepCode: "D_PLUS_1",
    offsetDays: 1,
    action: "NOTIFY",
    channels: bothChannels,
    templateCode: "COLLECTION_OVERDUE_FIRST",
    enabled: true,
    sortOrder: 3,
  },
  {
    cadenceKind: "INSTALLMENT",
    stepCode: "D_PLUS_7",
    offsetDays: 7,
    action: "NOTIFY_AND_TASK",
    channels: bothChannels,
    templateCode: "COLLECTION_OVERDUE_FOLLOW_UP",
    enabled: true,
    sortOrder: 4,
  },
  {
    cadenceKind: "INSTALLMENT",
    stepCode: "D_PLUS_15",
    offsetDays: 15,
    action: "MANUAL_REVIEW",
    channels: [],
    templateCode: null,
    enabled: true,
    sortOrder: 5,
  },
  {
    cadenceKind: "WEEKLY_RENTAL",
    stepCode: "D_MINUS_1",
    offsetDays: -1,
    action: "NOTIFY",
    channels: bothChannels,
    templateCode: "COLLECTION_RENTAL_REMINDER",
    enabled: true,
    sortOrder: 1,
  },
  {
    cadenceKind: "WEEKLY_RENTAL",
    stepCode: "D_0",
    offsetDays: 0,
    action: "NOTIFY",
    channels: bothChannels,
    templateCode: "COLLECTION_RENTAL_DUE_TODAY",
    enabled: true,
    sortOrder: 2,
  },
];

export const COLLECTION_TEMPLATE_CODES = [
  "COLLECTION_REMINDER_BEFORE_DUE",
  "COLLECTION_DUE_TODAY",
  "COLLECTION_OVERDUE_FIRST",
  "COLLECTION_OVERDUE_FOLLOW_UP",
  "COLLECTION_RENTAL_REMINDER",
  "COLLECTION_RENTAL_DUE_TODAY",
] as const;
export type CollectionTemplateCode = (typeof COLLECTION_TEMPLATE_CODES)[number];

/** Código do passo a partir do deslocamento: -3 → D_MINUS_3, 0 → D_0, 7 → D_PLUS_7. */
export function collectionStepCode(offsetDays: number): string {
  if (!Number.isInteger(offsetDays)) throw new Error("O deslocamento precisa ser inteiro.");
  if (offsetDays === 0) return "D_0";
  return offsetDays < 0 ? `D_MINUS_${-offsetDays}` : `D_PLUS_${offsetDays}`;
}

/** Aluguel semanal (ou diário) usa a régua curta; o resto usa a de parcelas. */
export function collectionCadenceKindFor(frequency: string): CollectionCadenceKind {
  return frequency === "WEEKLY" || frequency === "DAILY" ? "WEEKLY_RENTAL" : "INSTALLMENT";
}

// ---------------------------------------------------------------------------
// Datas e fuso
// ---------------------------------------------------------------------------

const isoDatePattern = /^(\d{4})-(\d{2})-(\d{2})$/;

function assertIsoDate(value: string): void {
  const match = isoDatePattern.exec(value);
  if (!match) throw new Error(`Data inválida: ${value}.`);
  const date = new Date(`${value}T00:00:00Z`);
  if (Number.isNaN(date.getTime()) || date.toISOString().slice(0, 10) !== value) {
    throw new Error(`Data inválida: ${value}.`);
  }
}

export function addDaysIso(date: string, days: number): string {
  assertIsoDate(date);
  const value = new Date(`${date}T00:00:00Z`);
  value.setUTCDate(value.getUTCDate() + days);
  return value.toISOString().slice(0, 10);
}

export function daysBetweenIso(from: string, to: string): number {
  assertIsoDate(from);
  assertIsoDate(to);
  return Math.round((Date.parse(`${to}T00:00:00Z`) - Date.parse(`${from}T00:00:00Z`)) / 86_400_000);
}

const formatterCache = new Map<string, Intl.DateTimeFormat>();

function zonedFormatter(timezone: string): Intl.DateTimeFormat {
  let formatter = formatterCache.get(timezone);
  if (!formatter) {
    formatter = new Intl.DateTimeFormat("en-CA", {
      timeZone: timezone,
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
      second: "2-digit",
      hourCycle: "h23",
    });
    formatterCache.set(timezone, formatter);
  }
  return formatter;
}

export interface ZonedParts {
  /** Data local yyyy-mm-dd. */
  date: string;
  hour: number;
  minute: number;
  second: number;
}

/** Data e hora locais de um instante no fuso informado. */
export function zonedParts(instant: Date, timezone: string): ZonedParts {
  const parts = Object.fromEntries(
    zonedFormatter(timezone)
      .formatToParts(instant)
      .map((part) => [part.type, part.value]),
  ) as Record<string, string>;
  return {
    date: `${parts.year}-${parts.month}-${parts.day}`,
    hour: Number(parts.hour) % 24,
    minute: Number(parts.minute),
    second: Number(parts.second),
  };
}

/** Instante UTC de `date` às `hour`:00 no fuso informado. */
export function zonedTimeToUtc(date: string, hour: number, timezone: string): Date {
  assertIsoDate(date);
  const [year, month, day] = date.split("-").map(Number);
  const guess = Date.UTC(year, month - 1, day, hour, 0, 0);
  // Duas iterações resolvem fusos com horário de verão.
  let result = guess;
  for (let index = 0; index < 2; index += 1) {
    const local = zonedParts(new Date(result), timezone);
    const [ly, lm, ld] = local.date.split("-").map(Number);
    const asUtc = Date.UTC(ly, lm - 1, ld, local.hour, local.minute, local.second);
    result += guess - asUtc;
  }
  return new Date(result);
}

export function isWithinSendWindow(
  instant: Date,
  settings: Pick<
    CollectionCadenceSettings,
    "timezone" | "sendWindowStartHour" | "sendWindowEndHour"
  >,
): boolean {
  const { hour } = zonedParts(instant, settings.timezone);
  return hour >= settings.sendWindowStartHour && hour < settings.sendWindowEndHour;
}

// ---------------------------------------------------------------------------
// Planejamento (mesmo algoritmo do SQL)
// ---------------------------------------------------------------------------

export const OPEN_INSTALLMENT_STATUSES = ["PLANNED", "OPEN", "PARTIALLY_PAID", "OVERDUE"] as const;
export const CLOSED_INSTALLMENT_STATUSES = ["PAID", "CANCELLED", "RENEGOTIATED"] as const;

export interface CollectionInstallment {
  id: string;
  dueDate: string;
  status: string;
  frequency: string;
  originalAmountCents: bigint;
  paidAmountCents: bigint;
}

export type CollectionDispatchStatus =
  "SCHEDULED" | "DISPATCHED" | "SKIPPED" | "CANCELLED" | "FAILED";

export interface PlannedCollectionDispatch {
  installmentId: string;
  cadenceKind: CollectionCadenceKind;
  stepCode: string;
  action: CollectionStepAction;
  plannedDate: string;
  status: Extract<CollectionDispatchStatus, "SCHEDULED" | "SKIPPED">;
  statusReason: string | null;
  scheduledAt: Date;
  channels: CollectionChannel[];
  templateCode: string | null;
}

/** Tarefa e revisão manual atrasadas além disso não são mais criadas. */
export const COLLECTION_TASK_CATCH_UP_DAYS = 30;
/** Parcelas vencidas há mais tempo ficam fora da régua (limite da busca no SQL). */
export const COLLECTION_LOOKBACK_DAYS = 120;

export function collectionDispatchKey(installmentId: string, stepCode: string): string {
  return `${installmentId}:${stepCode}`;
}

/** Parcela sem saldo ou encerrada não recebe mais nenhum passo. */
export function isInstallmentCollectible(installment: CollectionInstallment): boolean {
  return (
    (OPEN_INSTALLMENT_STATUSES as readonly string[]).includes(installment.status) &&
    installment.paidAmountCents < installment.originalAmountCents
  );
}

export function effectiveCollectionSteps(
  steps: readonly CollectionCadenceStep[],
  kind: CollectionCadenceKind,
): CollectionCadenceStep[] {
  return steps
    .filter((step) => step.cadenceKind === kind && step.enabled)
    .sort((left, right) => left.offsetDays - right.offsetDays || left.sortOrder - right.sortOrder);
}

export interface PlanCollectionInput {
  now: Date;
  settings: CollectionCadenceSettings;
  steps: readonly CollectionCadenceStep[];
  installments: readonly CollectionInstallment[];
  /** Chaves `parcela:passo` já agendadas (qualquer status). */
  existingKeys: ReadonlySet<string>;
}

/**
 * Cria só os passos cuja data local já chegou e que ainda não existem.
 *
 * - aviso (`NOTIFY`) só sai no próprio dia, dentro da janela; fora dela fica
 *   `SKIPPED` com `JANELA_PERDIDA` e nunca é reenviado;
 * - tarefa e revisão manual valem com até 30 dias de atraso (saem na hora);
 * - antes das 8h o envio fica agendado para o início da janela.
 */
export function planCollectionDispatches(input: PlanCollectionInput): PlannedCollectionDispatch[] {
  const { settings } = input;
  if (!settings.enabled) return [];
  const local = zonedParts(input.now, settings.timezone);
  const windowStart = (date: string) =>
    zonedTimeToUtc(date, settings.sendWindowStartHour, settings.timezone);
  const result: PlannedCollectionDispatch[] = [];

  for (const installment of input.installments) {
    if (!isInstallmentCollectible(installment)) continue;
    if (installment.dueDate < addDaysIso(local.date, -COLLECTION_LOOKBACK_DAYS)) continue;
    const kind = collectionCadenceKindFor(installment.frequency);
    for (const step of effectiveCollectionSteps(input.steps, kind)) {
      const plannedDate = addDaysIso(installment.dueDate, step.offsetDays);
      if (plannedDate > local.date) continue;
      const key = collectionDispatchKey(installment.id, step.stepCode);
      if (input.existingKeys.has(key)) continue;

      const sameDay = plannedDate === local.date;
      const beforeWindowEnd = sameDay && local.hour < settings.sendWindowEndHour;
      const sendsMessages = step.action !== "MANUAL_REVIEW" && step.channels.length > 0;
      const scheduledAt =
        beforeWindowEnd && sendsMessages && input.now < windowStart(plannedDate)
          ? windowStart(plannedDate)
          : input.now;

      const missedWindow = step.action === "NOTIFY" && !beforeWindowEnd;
      const tooLate =
        step.action !== "NOTIFY" &&
        plannedDate < addDaysIso(local.date, -COLLECTION_TASK_CATCH_UP_DAYS);
      result.push({
        installmentId: installment.id,
        cadenceKind: kind,
        stepCode: step.stepCode,
        action: step.action,
        plannedDate,
        status: missedWindow || tooLate ? "SKIPPED" : "SCHEDULED",
        statusReason: missedWindow ? "JANELA_PERDIDA" : tooLate ? "FORA_DO_PRAZO" : null,
        scheduledAt,
        channels: [...step.channels],
        templateCode: step.templateCode,
      });
    }
  }
  return result;
}

export interface CollectionDispatchState {
  installmentId: string;
  stepCode: string;
  status: CollectionDispatchStatus;
  statusReason: string | null;
}

/** Ao receber a baixa, os passos ainda pendentes são cancelados. */
export function stopCollectionAfterPayment<T extends CollectionDispatchState>(
  dispatches: readonly T[],
  installment: CollectionInstallment,
): T[] {
  if (isInstallmentCollectible(installment)) return [...dispatches];
  const reason =
    installment.status === "PAID" || installment.paidAmountCents >= installment.originalAmountCents
      ? "PARCELA_PAGA"
      : "PARCELA_ENCERRADA";
  return dispatches.map((dispatch) =>
    dispatch.installmentId === installment.id && dispatch.status === "SCHEDULED"
      ? { ...dispatch, status: "CANCELLED", statusReason: reason }
      : dispatch,
  );
}

// ---------------------------------------------------------------------------
// Validação da configuração (mesmas regras de command_save_collection_cadence)
// ---------------------------------------------------------------------------

export const COLLECTION_OFFSET_MIN = -30;
export const COLLECTION_OFFSET_MAX = 90;

export function validateCollectionCadence(
  settings: CollectionCadenceSettings,
  steps: readonly CollectionCadenceStep[],
): string[] {
  const errors: string[] = [];
  const { sendWindowStartHour: start, sendWindowEndHour: end } = settings;
  if (!Number.isInteger(start) || !Number.isInteger(end) || start < 0 || end > 24 || start >= end) {
    errors.push("A janela de envio precisa começar antes de terminar, entre 0h e 24h.");
  }
  try {
    zonedFormatter(settings.timezone);
  } catch {
    errors.push("Fuso horário inválido.");
  }
  if (settings.portalBaseUrl) {
    try {
      const url = new URL(settings.portalBaseUrl);
      if (url.protocol !== "https:") errors.push("O endereço do portal precisa usar https.");
    } catch {
      errors.push("Endereço do portal inválido.");
    }
  }
  const seen = new Set<string>();
  for (const step of steps) {
    const label = `${step.cadenceKind === "WEEKLY_RENTAL" ? "Aluguel semanal" : "Parcelas"} ${step.stepCode}`;
    if (!Number.isInteger(step.offsetDays)) errors.push(`${label}: dias precisam ser inteiros.`);
    else if (step.offsetDays < COLLECTION_OFFSET_MIN || step.offsetDays > COLLECTION_OFFSET_MAX) {
      errors.push(
        `${label}: use entre ${-COLLECTION_OFFSET_MIN} dias antes e ${COLLECTION_OFFSET_MAX} dias depois.`,
      );
    }
    const key = `${step.cadenceKind}:${step.stepCode}`;
    if (seen.has(key)) errors.push(`${label}: passo repetido.`);
    seen.add(key);
    if (step.action !== "MANUAL_REVIEW") {
      if (step.channels.length === 0) errors.push(`${label}: escolha pelo menos um canal.`);
      if (!step.templateCode) errors.push(`${label}: escolha a mensagem.`);
    }
    if (step.channels.some((channel) => !COLLECTION_CHANNELS.includes(channel))) {
      errors.push(`${label}: canal inválido.`);
    }
  }
  return errors;
}

// ---------------------------------------------------------------------------
// Mensagens (mesmo texto dos templates globais da migration)
// ---------------------------------------------------------------------------

export interface CollectionTemplateText {
  subject: string;
  whatsapp: string;
  email: string;
}

export const COLLECTION_TEMPLATES: Record<CollectionTemplateCode, CollectionTemplateText> = {
  COLLECTION_REMINDER_BEFORE_DUE: {
    subject: "Lembrete: parcela vence em {{installment.dueDate}}",
    whatsapp:
      "Olá, {{customer.firstName}}! A parcela {{installment.label}} com a {{organization.name}} vence em {{installment.dueDate}}. Valor: {{amount.updated}}. Pague por Pix ou boleto em {{links.secondCopy}} (informe seu CPF ou CNPJ). Se já pagou, desconsidere.",
    email:
      "Olá, {{customer.firstName}}.\n\nA parcela {{installment.label}} com a {{organization.name}} vence em {{installment.dueDate}}.\nValor: {{amount.updated}}.\n\nPara pagar por Pix ou boleto, acesse {{links.secondCopy}} e informe seu CPF ou CNPJ.\n\nSe já pagou, desconsidere esta mensagem.",
  },
  COLLECTION_DUE_TODAY: {
    subject: "Sua parcela vence hoje",
    whatsapp:
      "Olá, {{customer.firstName}}! A parcela {{installment.label}} com a {{organization.name}} vence hoje ({{installment.dueDate}}). Valor: {{amount.updated}}. Segunda via por Pix ou boleto: {{links.secondCopy}}. Se já pagou, desconsidere.",
    email:
      "Olá, {{customer.firstName}}.\n\nA parcela {{installment.label}} com a {{organization.name}} vence hoje ({{installment.dueDate}}).\nValor: {{amount.updated}}.\n\nSegunda via por Pix ou boleto: {{links.secondCopy}}\n\nSe já pagou, desconsidere esta mensagem.",
  },
  COLLECTION_OVERDUE_FIRST: {
    subject: "Parcela vencida em {{installment.dueDate}}",
    whatsapp:
      "Olá, {{customer.firstName}}. Não identificamos o pagamento da parcela {{installment.label}} com a {{organization.name}}, vencida em {{installment.dueDate}}. Valor atualizado com multa e juros: {{amount.updated}}. Segunda via: {{links.secondCopy}}. Se já pagou, desconsidere.",
    email:
      "Olá, {{customer.firstName}}.\n\nNão identificamos o pagamento da parcela {{installment.label}} com a {{organization.name}}, vencida em {{installment.dueDate}}.\nValor original: {{amount.original}}.\nMulta: {{amount.lateFee}}. Juros: {{amount.interest}}.\nValor atualizado: {{amount.updated}}.\n\nSegunda via por Pix ou boleto: {{links.secondCopy}}\n\nSe já pagou, desconsidere esta mensagem.",
  },
  COLLECTION_OVERDUE_FOLLOW_UP: {
    subject: "Parcela em atraso há {{installment.daysLate}} dias",
    whatsapp:
      "Olá, {{customer.firstName}}. A parcela {{installment.label}} com a {{organization.name}} está em atraso desde {{installment.dueDate}}. Valor atualizado com multa e juros: {{amount.updated}}. Regularize pela segunda via em {{links.secondCopy}}. Nossa equipe vai entrar em contato para ajudar.",
    email:
      "Olá, {{customer.firstName}}.\n\nA parcela {{installment.label}} com a {{organization.name}} está em atraso desde {{installment.dueDate}}.\nValor original: {{amount.original}}.\nMulta: {{amount.lateFee}}. Juros: {{amount.interest}}.\nValor atualizado: {{amount.updated}}.\n\nRegularize pela segunda via: {{links.secondCopy}}\n\nNossa equipe vai entrar em contato para ajudar.",
  },
  COLLECTION_RENTAL_REMINDER: {
    subject: "Aluguel semanal vence amanhã",
    whatsapp:
      "Olá, {{customer.firstName}}! O aluguel semanal com a {{organization.name}} vence amanhã ({{installment.dueDate}}). Valor: {{amount.updated}}. Pague por Pix ou boleto em {{links.secondCopy}}. Se já pagou, desconsidere.",
    email:
      "Olá, {{customer.firstName}}.\n\nO aluguel semanal com a {{organization.name}} vence amanhã ({{installment.dueDate}}).\nValor: {{amount.updated}}.\n\nPague por Pix ou boleto em {{links.secondCopy}}\n\nSe já pagou, desconsidere esta mensagem.",
  },
  COLLECTION_RENTAL_DUE_TODAY: {
    subject: "Aluguel semanal vence hoje",
    whatsapp:
      "Olá, {{customer.firstName}}! O aluguel semanal com a {{organization.name}} vence hoje ({{installment.dueDate}}). Valor: {{amount.updated}}. Segunda via por Pix ou boleto: {{links.secondCopy}}. Se já pagou, desconsidere.",
    email:
      "Olá, {{customer.firstName}}.\n\nO aluguel semanal com a {{organization.name}} vence hoje ({{installment.dueDate}}).\nValor: {{amount.updated}}.\n\nSegunda via por Pix ou boleto: {{links.secondCopy}}\n\nSe já pagou, desconsidere esta mensagem.",
  },
};

/** Só o primeiro nome: a mensagem nunca leva nome completo, CPF/CNPJ ou placa. */
export function collectionFirstName(displayName: string): string {
  const first = displayName.trim().split(/\s+/)[0] ?? "";
  return first || "cliente";
}

export function secondCopyUrl(portalBaseUrl: string | null): string {
  const base = (portalBaseUrl ?? "").trim().replace(/\/+$/, "");
  return base ? `${base}/segunda-via` : "/segunda-via";
}

function formatDateBR(date: string): string {
  assertIsoDate(date);
  const [year, month, day] = date.split("-");
  return `${day}/${month}/${year}`;
}

function formatCents(value: bigint): string {
  const negative = value < 0n;
  const absolute = negative ? -value : value;
  const grouped = (absolute / 100n).toString().replace(/\B(?=(\d{3})+(?!\d))/g, ".");
  return `${negative ? "-" : ""}R$ ${grouped},${(absolute % 100n).toString().padStart(2, "0")}`;
}

export interface CollectionMessageInput {
  customerDisplayName: string;
  organizationName: string;
  installmentLabel: string;
  dueDate: string;
  daysLate: number;
  originalCents: bigint;
  lateFeeCents: bigint;
  interestCents: bigint;
  updatedCents: bigint;
  portalBaseUrl: string | null;
}

export function collectionMessageValues(input: CollectionMessageInput): Record<string, string> {
  return {
    "customer.firstName": collectionFirstName(input.customerDisplayName),
    "organization.name": input.organizationName,
    "installment.label": input.installmentLabel,
    "installment.dueDate": formatDateBR(input.dueDate),
    "installment.daysLate": String(Math.max(input.daysLate, 0)),
    "amount.original": formatCents(input.originalCents),
    "amount.lateFee": formatCents(input.lateFeeCents),
    "amount.interest": formatCents(input.interestCents),
    "amount.updated": formatCents(input.updatedCents),
    "links.secondCopy": secondCopyUrl(input.portalBaseUrl),
  };
}

/** Mesma substituição de `app.render_collection_template`: chave desconhecida vira vazio. */
export function renderCollectionTemplate(template: string, values: Record<string, string>): string {
  return template.replace(
    /{{\s*([a-zA-Z0-9_.]+)\s*}}/g,
    (_match, key: string) => values[key] ?? "",
  );
}

// ---------------------------------------------------------------------------
// Mensalidades do plano (empresa de planos, como a Luto Cruzeiro do Sul)
//
// Espelho de `supabase/migrations/202610200240_luto_regua_mensalidade.sql`
// (`app.plan_collection_steps`, `app.plan_collection_text` e
// `app.run_plan_collection_cadence`). Os passos, os dias e os textos vêm do
// bloco `planRules.collectionCadence` (config/luto-cruzeiro/business-rules.v1.json).
// Nada sai enquanto o dono não aprovar (`approvedByOwner`), o passo não estiver
// ligado e os dias não forem respondidos pelo cliente. Os passos e textos
// padrão de veículos (acima) nunca valem para as mensalidades do plano.
// ---------------------------------------------------------------------------

export const PLAN_COLLECTION_KIND = "PLAN_MONTHLY" as const;
export type PlanCollectionKind = typeof PLAN_COLLECTION_KIND;

export const PLAN_COLLECTION_TEMPLATE_CODES = [
  "PLAN_REMINDER_BEFORE_DUE",
  "PLAN_DUE_TODAY",
  "PLAN_OVERDUE_FIRST",
  "PLAN_OVERDUE_FOLLOW_UP",
] as const;
export type PlanCollectionTemplateCode = (typeof PLAN_COLLECTION_TEMPLATE_CODES)[number];

/** Palavras de outros negócios que nunca podem sair numa mensagem do plano. */
export const PLAN_COLLECTION_FORBIDDEN_WORDS = /parcela|ve[ií]culo|aluguel|placa/iu;

const PLAN_PENDING = "PENDENTE_CLIENTE";
const PLAN_EXAMPLE = "EXEMPLO_ILUSTRATIVO";

export interface PlanCollectionStep {
  stepCode: string;
  /** null enquanto o cliente não responder os dias. */
  offsetDays: number | null;
  action: CollectionStepAction;
  channels: CollectionChannel[];
  templateCode: string | null;
  /** O passo sai de verdade: dono aprovou, passo ligado e dias respondidos. */
  enabled: boolean;
  /** O que o planRules pede para o passo (antes da aprovação do dono). */
  configuredEnabled: boolean;
  /** O que falta: offsetDays (dias), enabled (passo desligado), approvedByOwner, channels. */
  pending: string[];
  sortOrder: number;
}

export interface PlanCollectionMessage {
  subject: string | null;
  whatsapp: string | null;
  email: string | null;
}

export interface PlanCollectionCadence {
  approvedByOwner: boolean;
  steps: PlanCollectionStep[];
  messages: Record<string, PlanCollectionMessage>;
}

function planRecord(value: unknown): Record<string, unknown> | null {
  return typeof value === "object" && value !== null && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : null;
}

/** Texto do planRules; pendente, exemplo, vazio ou com palavra proibida = null. */
export function planCollectionText(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const text = value.trim();
  if (!text || text === PLAN_PENDING || text === PLAN_EXAMPLE) return null;
  return PLAN_COLLECTION_FORBIDDEN_WORDS.test(text) ? null : text;
}

/** Mesmas regras de `app.plan_collection_steps`. */
export function resolvePlanCollectionCadence(planRules: unknown): PlanCollectionCadence {
  const section = planRecord(planRecord(planRules)?.collectionCadence) ?? {};
  const approvedByOwner = section.approvedByOwner === true;
  const rawSteps = Array.isArray(section.steps) ? section.steps : [];
  const seen = new Set<string>();
  const steps: PlanCollectionStep[] = [];
  rawSteps.forEach((raw, index) => {
    const row = planRecord(raw);
    if (!row) return;
    const stepCode = typeof row.code === "string" ? row.code.trim().toUpperCase() : "";
    if (!/^[A-Z0-9_]{2,40}$/.test(stepCode) || seen.has(stepCode)) return;
    if (!(COLLECTION_STEP_ACTIONS as readonly unknown[]).includes(row.action)) return;
    seen.add(stepCode);
    const action = row.action as CollectionStepAction;
    const offset = row.offsetDays;
    const offsetDays =
      typeof offset === "number" &&
      Number.isInteger(offset) &&
      offset >= COLLECTION_OFFSET_MIN &&
      offset <= COLLECTION_OFFSET_MAX
        ? offset
        : null;
    const channels =
      action === "MANUAL_REVIEW" || !Array.isArray(row.channels)
        ? []
        : [
            ...new Set(
              row.channels.filter((channel): channel is CollectionChannel =>
                (COLLECTION_CHANNELS as readonly unknown[]).includes(channel),
              ),
            ),
          ].sort();
    const templateCode =
      action === "MANUAL_REVIEW" || typeof row.template !== "string" ? null : row.template;
    const configuredEnabled = row.enabled === true;
    const usable = action === "MANUAL_REVIEW" || (channels.length > 0 && templateCode !== null);
    const pending: string[] = [];
    if (offsetDays === null) pending.push("offsetDays");
    if (!configuredEnabled) pending.push("enabled");
    if (!approvedByOwner) pending.push("approvedByOwner");
    if (!usable) pending.push("channels");
    steps.push({
      stepCode,
      offsetDays,
      action,
      channels,
      templateCode,
      enabled: pending.length === 0,
      configuredEnabled,
      pending,
      sortOrder: index + 1,
    });
  });

  const messages: Record<string, PlanCollectionMessage> = {};
  for (const [code, value] of Object.entries(planRecord(section.messages) ?? {})) {
    const row = planRecord(value);
    if (!row) continue;
    messages[code] = {
      subject: planCollectionText(row.subject),
      whatsapp: planCollectionText(row.whatsapp),
      email: planCollectionText(row.email),
    };
  }
  return { approvedByOwner, steps, messages };
}

export interface PlanCollectionMessageInput {
  customerDisplayName: string;
  organizationName: string;
  planName: string;
  dueDate: string;
  daysLate: number;
  originalCents: bigint;
  lateFeeCents: bigint;
  interestCents: bigint;
  updatedCents: bigint;
  portalBaseUrl: string | null;
}

/** Valores dos textos do plano (mesmas chaves de `app.plan_collection_message_values`). */
export function planCollectionMessageValues(
  input: PlanCollectionMessageInput,
): Record<string, string> {
  return {
    "customer.firstName": collectionFirstName(input.customerDisplayName),
    "organization.name": input.organizationName,
    "plan.name": input.planName,
    "monthly.dueDate": formatDateBR(input.dueDate),
    "monthly.daysLate": String(Math.max(input.daysLate, 0)),
    "amount.original": formatCents(input.originalCents),
    "amount.lateFee": formatCents(input.lateFeeCents),
    "amount.interest": formatCents(input.interestCents),
    "amount.updated": formatCents(input.updatedCents),
    "links.secondCopy": secondCopyUrl(input.portalBaseUrl),
  };
}

/** Mensalidade da família: tudo do plano que vence no mesmo dia. */
export interface PlanMonthlyFee {
  /** Conta da família (customer_accounts.id). */
  customerAccountId: string;
  dueDate: string;
  /** Ainda tem saldo em aberto. */
  open: boolean;
}

export function planCollectionDispatchKey(
  customerAccountId: string,
  dueDate: string,
  stepCode: string,
): string {
  return `${customerAccountId}:${dueDate}:${stepCode}`;
}

export interface PlannedPlanCollectionDispatch extends Omit<
  PlannedCollectionDispatch,
  "installmentId" | "cadenceKind"
> {
  customerAccountId: string;
  dueDate: string;
  cadenceKind: PlanCollectionKind;
}

/**
 * Mesmo planejamento das parcelas (janela comercial, aviso só no dia, tarefa
 * com até 30 dias de atraso), aplicado à mensalidade da família. Só passos
 * `enabled` entram.
 */
export function planMonthlyCollectionDispatches(input: {
  now: Date;
  settings: CollectionCadenceSettings;
  steps: readonly PlanCollectionStep[];
  monthlyFees: readonly PlanMonthlyFee[];
  /** Chaves `conta:vencimento:passo` já agendadas (qualquer status). */
  existingKeys: ReadonlySet<string>;
}): PlannedPlanCollectionDispatch[] {
  const steps: CollectionCadenceStep[] = input.steps
    .filter((step) => step.enabled && step.offsetDays !== null)
    .map((step) => ({
      cadenceKind: "INSTALLMENT",
      stepCode: step.stepCode,
      offsetDays: step.offsetDays as number,
      action: step.action,
      channels: [...step.channels],
      templateCode: step.templateCode,
      enabled: true,
      sortOrder: step.sortOrder,
    }));
  const fees = new Map<string, PlanMonthlyFee>();
  const installments: CollectionInstallment[] = input.monthlyFees.map((fee) => {
    const id = `${fee.customerAccountId}:${fee.dueDate}`;
    fees.set(id, fee);
    return {
      id,
      dueDate: fee.dueDate,
      status: fee.open ? "OPEN" : "PAID",
      frequency: "MONTHLY",
      originalAmountCents: 1n,
      paidAmountCents: fee.open ? 0n : 1n,
    };
  });
  // A chave da parcela (`id:passo`) é a mesma de planCollectionDispatchKey.
  return planCollectionDispatches({
    now: input.now,
    settings: input.settings,
    steps,
    installments,
    existingKeys: input.existingKeys,
  }).map(({ installmentId, cadenceKind: _kind, ...rest }) => {
    const fee = fees.get(installmentId) as PlanMonthlyFee;
    return {
      ...rest,
      customerAccountId: fee.customerAccountId,
      dueDate: fee.dueDate,
      cadenceKind: PLAN_COLLECTION_KIND,
    };
  });
}
