import {
  COLLECTION_CHANNELS,
  COLLECTION_STEP_ACTIONS,
  COLLECTION_CADENCE_KINDS,
  DEFAULT_COLLECTION_SETTINGS,
  DEFAULT_COLLECTION_STEPS,
  collectionStepCode,
  planCollectionText,
  validateCollectionCadence,
  type CollectionCadenceKind,
  type CollectionCadenceSettings,
  type CollectionCadenceStep,
  type CollectionChannel,
  type CollectionStepAction,
  type PlanCollectionCadence,
  type PlanCollectionMessage,
  type PlanCollectionStep,
} from "@yatta/domain";
import { env } from "../../lib/env";
import { supabase } from "../../lib/supabase";

/**
 * Régua de cobrança do parceiro (migration 202610170014).
 *
 * Lê pela função `collection_cadence_effective` e grava só pelo comando
 * `command_save_collection_cadence`, que exige `settings.write`.
 *
 * Empresa de planos (módulo funerário) recebe também `planCadence`: a régua das
 * mensalidades (migration 202610200240), com passos e textos do planRules. A
 * tela só mostra esses passos; quem muda dias e textos são as regras do plano.
 */

export const COLLECTION_CADENCE_RPC = "collection_cadence_effective";
export const SAVE_COLLECTION_CADENCE_RPC = "command_save_collection_cadence";

export interface CollectionCadenceConfig {
  organizationId: string;
  settings: CollectionCadenceSettings;
  /** Endereço usado no link quando `portalBaseUrl` está vazio (domínio do portal). */
  resolvedPortalBaseUrl: string | null;
  customized: boolean;
  steps: CollectionCadenceStep[];
  /** Régua das mensalidades do plano; null para quem não é empresa de planos. */
  planCadence: PlanCollectionCadence | null;
}

export const cadenceKindLabels: Record<CollectionCadenceKind, string> = {
  INSTALLMENT: "Parcelas de venda",
  WEEKLY_RENTAL: "Aluguel semanal",
};

/** Nomes neutros para tenants sem veículos (ex.: locação de imóveis). */
export const neutralCadenceKindLabels: Record<CollectionCadenceKind, string> = {
  INSTALLMENT: "Parcelas",
  WEEKLY_RENTAL: "Cobranças semanais",
};

export const stepActionLabels: Record<CollectionStepAction, string> = {
  NOTIFY: "Aviso",
  NOTIFY_AND_TASK: "Aviso e tarefa de cobrança",
  MANUAL_REVIEW: "Revisão manual",
};

export const channelLabels: Record<CollectionChannel, string> = {
  WHATSAPP: "WhatsApp (EVA)",
  EMAIL: "E-mail",
};

export const templateLabels: Record<string, string> = {
  COLLECTION_REMINDER_BEFORE_DUE: "Lembrete antes do vencimento",
  COLLECTION_DUE_TODAY: "Vence hoje",
  COLLECTION_OVERDUE_FIRST: "Primeiro aviso de atraso",
  COLLECTION_OVERDUE_FOLLOW_UP: "Atraso com cobrança",
  COLLECTION_RENTAL_REMINDER: "Aluguel: vence amanhã",
  COLLECTION_RENTAL_DUE_TODAY: "Aluguel: vence hoje",
};

export const neutralTemplateLabels: Record<string, string> = {
  ...templateLabels,
  COLLECTION_RENTAL_REMINDER: "Semanal: vence amanhã",
  COLLECTION_RENTAL_DUE_TODAY: "Semanal: vence hoje",
};

/** Mensagens da mensalidade do plano (empresa de planos). */
export const planTemplateLabels: Record<string, string> = {
  PLAN_REMINDER_BEFORE_DUE: "Lembrete antes do vencimento",
  PLAN_DUE_TODAY: "Mensalidade vence hoje",
  PLAN_OVERDUE_FIRST: "Primeiro aviso de atraso",
  PLAN_OVERDUE_FOLLOW_UP: "Atraso com cobrança",
};

export interface CollectionCadenceTexts {
  description: string;
  /** Frase do interruptor "Régua ligada". */
  stopHint: string;
  kinds: Record<CollectionCadenceKind, string>;
  templates: Record<string, string>;
}

/**
 * Textos da régua conforme os módulos: com veículos, fala de venda parcelada e
 * aluguel semanal; sem eles, fala só de parcelas e cobranças semanais.
 */
export function collectionCadenceTexts(hasVehicles: boolean): CollectionCadenceTexts {
  return hasVehicles
    ? {
        description:
          "Lembretes e avisos automáticos das parcelas de venda e do aluguel semanal, com valor atualizado e link da segunda via.",
        stopHint: "Para sozinha quando a parcela recebe baixa. Nenhum passo é enviado duas vezes.",
        kinds: cadenceKindLabels,
        templates: templateLabels,
      }
    : {
        description:
          "Lembretes e avisos automáticos das parcelas dos contratos, com valor atualizado e link da segunda via.",
        stopHint: "Para sozinha quando a parcela recebe baixa. Nenhum passo é enviado duas vezes.",
        kinds: neutralCadenceKindLabels,
        templates: neutralTemplateLabels,
      };
}

/** Textos da régua da empresa de planos: mensalidade, plano e família. */
export const planCadenceTexts: CollectionCadenceTexts = {
  description:
    "Lembretes e avisos automáticos das mensalidades do plano da família, com valor atualizado e link da segunda via.",
  stopHint: "Para sozinha quando a mensalidade é paga. Nenhum passo é enviado duas vezes.",
  kinds: neutralCadenceKindLabels,
  templates: planTemplateLabels,
};

export function offsetLabel(offsetDays: number): string {
  if (offsetDays === 0) return "No dia do vencimento";
  const days = Math.abs(offsetDays);
  const unit = days === 1 ? "dia" : "dias";
  return offsetDays < 0 ? `${days} ${unit} antes` : `${days} ${unit} depois`;
}

function isOneOf<T extends string>(values: readonly T[], value: unknown): value is T {
  return typeof value === "string" && (values as readonly string[]).includes(value);
}

function toStep(raw: unknown, index: number): CollectionCadenceStep | null {
  if (!raw || typeof raw !== "object") return null;
  const row = raw as Record<string, unknown>;
  if (!isOneOf(COLLECTION_CADENCE_KINDS, row.cadenceKind)) return null;
  if (!isOneOf(COLLECTION_STEP_ACTIONS, row.action)) return null;
  const offsetDays = Number(row.offsetDays);
  if (!Number.isInteger(offsetDays)) return null;
  const channels = Array.isArray(row.channels)
    ? row.channels.filter((value): value is CollectionChannel =>
        isOneOf(COLLECTION_CHANNELS, value),
      )
    : [];
  return {
    cadenceKind: row.cadenceKind,
    stepCode: typeof row.stepCode === "string" ? row.stepCode : collectionStepCode(offsetDays),
    offsetDays,
    action: row.action,
    channels,
    templateCode: typeof row.templateCode === "string" ? row.templateCode : null,
    enabled: row.enabled !== false,
    sortOrder: Number.isInteger(row.sortOrder) ? Number(row.sortOrder) : index + 1,
  };
}

function toPlanStep(raw: unknown, index: number): PlanCollectionStep | null {
  if (!raw || typeof raw !== "object") return null;
  const row = raw as Record<string, unknown>;
  if (typeof row.stepCode !== "string" || !isOneOf(COLLECTION_STEP_ACTIONS, row.action)) {
    return null;
  }
  const offset = row.offsetDays;
  return {
    stepCode: row.stepCode,
    offsetDays: typeof offset === "number" && Number.isInteger(offset) ? offset : null,
    action: row.action,
    channels: Array.isArray(row.channels)
      ? row.channels.filter((value): value is CollectionChannel =>
          isOneOf(COLLECTION_CHANNELS, value),
        )
      : [],
    templateCode: typeof row.templateCode === "string" ? row.templateCode : null,
    // Só liga com a confirmação do banco: na dúvida, desligado.
    enabled: row.enabled === true,
    configuredEnabled: row.configuredEnabled === true,
    pending: Array.isArray(row.pending)
      ? row.pending.filter((value): value is string => typeof value === "string")
      : [],
    sortOrder: Number.isInteger(row.sortOrder) ? Number(row.sortOrder) : index + 1,
  };
}

/** Converte o bloco `planCadence` de `collection_cadence_effective`. */
export function mapPlanCadence(raw: unknown): PlanCollectionCadence | null {
  if (!raw || typeof raw !== "object") return null;
  const data = raw as Record<string, unknown>;
  const steps = Array.isArray(data.steps)
    ? data.steps.map(toPlanStep).filter((step): step is PlanCollectionStep => step !== null)
    : [];
  const messages: Record<string, PlanCollectionMessage> = {};
  if (data.messages && typeof data.messages === "object") {
    for (const [code, value] of Object.entries(data.messages as Record<string, unknown>)) {
      const row = value && typeof value === "object" ? (value as Record<string, unknown>) : {};
      // Mesmo filtro do banco: pendente ou com palavra de outro negócio não aparece.
      messages[code] = {
        subject: planCollectionText(row.subject),
        whatsapp: planCollectionText(row.whatsapp),
        email: planCollectionText(row.email),
      };
    }
  }
  return { approvedByOwner: data.approvedByOwner === true, steps, messages };
}

/** Converte a resposta de `collection_cadence_effective` no formato da tela. */
export function mapCollectionCadence(
  raw: unknown,
  organizationId: string,
): CollectionCadenceConfig {
  const data = raw && typeof raw === "object" ? (raw as Record<string, unknown>) : {};
  const settings =
    data.settings && typeof data.settings === "object"
      ? (data.settings as Record<string, unknown>)
      : {};
  const start = Number(settings.sendWindowStartHour);
  const end = Number(settings.sendWindowEndHour);
  const steps = Array.isArray(data.steps)
    ? data.steps.map(toStep).filter((step): step is CollectionCadenceStep => step !== null)
    : DEFAULT_COLLECTION_STEPS.map((step) => ({ ...step, channels: [...step.channels] }));
  return {
    organizationId,
    settings: {
      enabled: settings.enabled !== false,
      timezone:
        typeof settings.timezone === "string" && settings.timezone
          ? settings.timezone
          : DEFAULT_COLLECTION_SETTINGS.timezone,
      sendWindowStartHour: Number.isInteger(start)
        ? start
        : DEFAULT_COLLECTION_SETTINGS.sendWindowStartHour,
      sendWindowEndHour: Number.isInteger(end)
        ? end
        : DEFAULT_COLLECTION_SETTINGS.sendWindowEndHour,
      requireWhatsappOptIn: settings.requireWhatsappOptIn !== false,
      portalBaseUrl:
        typeof settings.portalBaseUrl === "string" && settings.portalBaseUrl
          ? settings.portalBaseUrl
          : null,
    },
    resolvedPortalBaseUrl:
      typeof settings.resolvedPortalBaseUrl === "string" ? settings.resolvedPortalBaseUrl : null,
    customized: settings.customized === true,
    steps,
    planCadence: mapPlanCadence(data.planCadence),
  };
}

/**
 * Só o funcionamento (janela, fuso, opt-in, portal), sem `steps`: o comando
 * não mexe em passo nenhum. É o que a empresa de planos grava pela tela.
 */
export function buildSaveCollectionSettingsInput(config: CollectionCadenceConfig) {
  return {
    organizationId: config.organizationId,
    settings: {
      enabled: config.settings.enabled,
      timezone: config.settings.timezone,
      sendWindowStartHour: config.settings.sendWindowStartHour,
      sendWindowEndHour: config.settings.sendWindowEndHour,
      requireWhatsappOptIn: config.settings.requireWhatsappOptIn,
      portalBaseUrl: config.settings.portalBaseUrl?.trim() || null,
    },
  };
}

/** Corpo do comando de gravação (camelCase, como a migration espera). */
export function buildSaveCollectionCadenceInput(config: CollectionCadenceConfig) {
  return {
    ...buildSaveCollectionSettingsInput(config),
    steps: config.steps.map((step) => ({
      cadenceKind: step.cadenceKind,
      stepCode: collectionStepCode(step.offsetDays),
      offsetDays: step.offsetDays,
      action: step.action,
      channels: step.action === "MANUAL_REVIEW" ? [] : step.channels,
      templateCode: step.action === "MANUAL_REVIEW" ? null : step.templateCode,
      enabled: step.enabled,
    })),
  };
}

function safeError(value: unknown, fallback: string): Error {
  const message =
    value && typeof value === "object" && "message" in value ? String(value.message) : "";
  const code = value && typeof value === "object" && "code" in value ? String(value.code) : "";
  if (code === "42501") {
    return new Error("Só o administrador do parceiro pode alterar a régua de cobrança.");
  }
  return new Error(message.trim() ? message : fallback);
}

// ---------------------------------------------------------------------------
// Modo demonstração (env.useMocks): estado em memória.
// ---------------------------------------------------------------------------

const mockStore = new Map<string, CollectionCadenceConfig>();

export function resetMockCollectionCadence() {
  mockStore.clear();
}

/**
 * Régua das mensalidades na demonstração: como o planRules nasce (dias e
 * textos pendentes do cliente, sem aprovação do dono). Só aparece na tela da
 * empresa de planos.
 */
function mockPlanCadence(): PlanCollectionCadence {
  const pending = ["offsetDays", "enabled", "approvedByOwner"];
  const both: CollectionChannel[] = ["EMAIL", "WHATSAPP"];
  const step = (
    stepCode: string,
    action: CollectionStepAction,
    templateCode: string | null,
    sortOrder: number,
  ): PlanCollectionStep => ({
    stepCode,
    offsetDays: null,
    action,
    channels: action === "MANUAL_REVIEW" ? [] : both,
    templateCode,
    enabled: false,
    configuredEnabled: false,
    pending,
    sortOrder,
  });
  const empty: PlanCollectionMessage = { subject: null, whatsapp: null, email: null };
  return {
    approvedByOwner: false,
    steps: [
      step("LEMBRETE_ANTES", "NOTIFY", "PLAN_REMINDER_BEFORE_DUE", 1),
      step("VENCE_HOJE", "NOTIFY", "PLAN_DUE_TODAY", 2),
      step("ATRASO_PRIMEIRO_AVISO", "NOTIFY", "PLAN_OVERDUE_FIRST", 3),
      step("ATRASO_COM_TAREFA", "NOTIFY_AND_TASK", "PLAN_OVERDUE_FOLLOW_UP", 4),
      step("REVISAO_MANUAL", "MANUAL_REVIEW", null, 5),
    ],
    messages: Object.fromEntries(
      Object.keys(planTemplateLabels).map((code) => [code, { ...empty }]),
    ),
  };
}

function defaultConfig(organizationId: string): CollectionCadenceConfig {
  return {
    organizationId,
    settings: { ...DEFAULT_COLLECTION_SETTINGS },
    resolvedPortalBaseUrl: null,
    customized: false,
    steps: DEFAULT_COLLECTION_STEPS.map((step) => ({ ...step, channels: [...step.channels] })),
    planCadence: mockPlanCadence(),
  };
}

// ---------------------------------------------------------------------------
// API
// ---------------------------------------------------------------------------

export async function fetchCollectionCadence(
  organizationId: string,
): Promise<CollectionCadenceConfig> {
  if (env.useMocks) {
    const current = mockStore.get(organizationId) ?? defaultConfig(organizationId);
    return structuredClone(current);
  }
  const response = await supabase.rpc(COLLECTION_CADENCE_RPC, {
    target_organization_id: organizationId,
  });
  if (response.error)
    throw safeError(response.error, "Não foi possível carregar a régua de cobrança.");
  return mapCollectionCadence(response.data as unknown, organizationId);
}

export async function saveCollectionCadence(
  config: CollectionCadenceConfig,
  options: { includeSteps?: boolean } = {},
): Promise<CollectionCadenceConfig> {
  const includeSteps = options.includeSteps !== false;
  const errors = validateCollectionCadence(config.settings, includeSteps ? config.steps : []);
  if (errors.length) throw new Error(errors[0]);
  const fullInput = includeSteps ? buildSaveCollectionCadenceInput(config) : null;
  const input = fullInput ?? buildSaveCollectionSettingsInput(config);
  if (env.useMocks) {
    const saved: CollectionCadenceConfig = {
      ...structuredClone(config),
      customized: true,
      steps: fullInput
        ? fullInput.steps.map((step, index) => ({
            ...step,
            templateCode: step.templateCode ?? null,
            sortOrder: index + 1,
          }))
        : structuredClone(config.steps),
    };
    mockStore.set(config.organizationId, saved);
    return structuredClone(saved);
  }
  const response = await supabase.rpc(SAVE_COLLECTION_CADENCE_RPC, { input });
  if (response.error)
    throw safeError(response.error, "Não foi possível salvar a régua de cobrança.");
  return mapCollectionCadence(response.data as unknown, config.organizationId);
}
