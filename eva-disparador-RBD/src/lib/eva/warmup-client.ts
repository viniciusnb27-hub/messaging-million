import { supabase } from "@/integrations/supabase/client";

/**
 * Yatta Aquecimento pelo Automind: o dono inscreve um chip do pool no
 * maturador externo (Automind, do Raul), o chip fica N dias lá (padrão 7) e só
 * depois entra no rodízio de venda. Tudo passa pela Edge Function
 * automind-warmup; o navegador nunca vê URL, credencial do chip nem do
 * Automind e nunca chama o Automind diretamente.
 */
export type AutomindStatus =
  | "none"
  | "enrolling"
  | "enrolled"
  | "removing"
  | "removed"
  | "error"
  | "unknown";

export type AutomindState = {
  status: AutomindStatus;
  lastOperation: "enroll" | "remove" | null;
  lastTrigger: "manual" | "kill_switch" | "retired" | "ready" | null;
  errorCode: string | null;
  enrolledAt: string | null;
  removedAt: string | null;
  stale: boolean;
  daysInWarmup: number;
  requiredDays: number;
  released: boolean;
  score: number;
  ready: boolean;
  connected: boolean;
  healthScore: number;
  failureStreak: number;
};

export type WarmupPoolMember = {
  memberId: string;
  deviceId: string;
  deviceName: string;
  persona: string;
  active: boolean;
  status: string;
  phoneSuffix: string;
  provider: string | null;
  /** true = chip comprado pela Salvy; false = chip próprio; ausente = servidor antigo. */
  salvyChip?: boolean;
  inSalesRotation: boolean;
  automind: AutomindState;
};

export type WarmupCandidate = {
  deviceId: string;
  name: string;
  status: string;
  phoneSuffix: string;
  salvyChip?: boolean;
  /** true = o chip tem agente ativo ou em drenagem (a Edge marca; ausente = servidor antigo). */
  inSalesRotation?: boolean;
};

export type WarmupOverview = {
  mechanism: "automind";
  enabled: boolean;
  requiredDays: number;
  budgetConfigured: boolean;
  ownerCanManage: boolean;
  pool: WarmupPoolMember[];
  candidates: WarmupCandidate[];
  automindEnabled: boolean;
  automindGate: string | null;
};

export type AutomindResult = {
  operation: "enroll" | "remove";
  called: boolean;
  status: AutomindStatus;
  code: string | null;
};

export const AUTOMIND_STATUS_LABELS: Record<AutomindStatus, string> = {
  none: "Fora do aquecimento",
  enrolling: "Iniciando aquecimento…",
  enrolled: "Aquecendo",
  removing: "Tirando…",
  removed: "Saiu do aquecimento",
  error: "Erro no aquecimento",
  unknown: "Resultado desconhecido",
};

export const TRIGGER_LABELS: Record<string, string> = {
  manual: "pelo dono",
  kill_switch: "aquecimento desligado",
  retired: "chip saiu do pool",
  ready: "dias cumpridos",
};

export const GATE_LABELS: Record<string, string> = {
  automind_warmup_disabled:
    "O aquecimento automático está desligado. Ligue em Integrações para aquecer chips.",
  automind_tenant_not_allowed: "O aquecimento automático ainda não foi liberado para esta empresa.",
};

const ERROR_MESSAGES: Record<string, string> = {
  warmup_owner_required: "Só o dono do EVA Flow opera o aquecimento.",
  warmup_pool_rejected:
    "Não foi possível alterar o aquecimento: o chip precisa estar vinculado à empresa e conectado (com número).",
  automind_warmup_disabled: "O aquecimento automático ainda não foi ligado. Ligue em Integrações.",
  automind_tenant_not_allowed: "Esta empresa não está liberada para o aquecimento automático.",
  automind_enroll_refused:
    "O chip não pode aquecer agora: aquecimento desligado, chip sem conexão ou já em uso nas vendas.",
  automind_remove_refused: "Não foi possível tirar o chip do aquecimento agora.",
  automind_audit_unavailable:
    "O aquecimento respondeu, mas a Eva não conseguiu registrar. Confira o chip antes de tentar de novo.",
  automind_release_rejected: "Não foi possível liberar o chip.",
  automind_days_rejected:
    "Não foi possível gravar os dias. Ligue antes o orçamento de chips na Salvy, em Integrações.",
  automind_resolve_rejected: "Nada a confirmar para este chip.",
  chip_in_sales_rotation: "Em uso por agente: tire o chip do agente antes de aquecer.",
  forbidden: "Operação não autorizada para esta empresa.",
};

export const AUTOMIND_RESULT_MESSAGES: Record<string, string> = {
  raul_upstream_timeout:
    "O aquecimento não respondeu a tempo. Confira o chip e registre antes de tentar de novo.",
  raul_upstream_unavailable:
    "O aquecimento estava fora do ar. Confira o chip e registre antes de tentar de novo.",
  raul_upstream_failure:
    "Falha de rede com o aquecimento. Confira o chip e registre antes de tentar de novo.",
  raul_auth_rejected: "O aquecimento recusou o acesso. Confira a conexão em Integrações.",
  raul_rate_limited: "O aquecimento pediu para esperar. Tente de novo mais tarde.",
  raul_request_rejected: "O aquecimento recusou o pedido.",
  raul_configuration_missing: "O aquecimento ainda não está configurado. Veja em Integrações.",
  automind_token_missing: "O chip ainda não tem a conexão cadastrada. Reconecte o chip.",
};

export function warmupErrorMessage(
  payload: unknown,
  fallback = "Não foi possível concluir.",
): string {
  const record =
    payload && typeof payload === "object" ? (payload as Record<string, unknown>) : null;
  const nested =
    record?.error && typeof record.error === "object"
      ? (record.error as Record<string, unknown>)
      : null;
  const code =
    typeof nested?.code === "string"
      ? nested.code
      : typeof record?.code === "string"
        ? record.code
        : typeof record?.error === "string"
          ? record.error
          : null;
  if (code) {
    const base = code.replace(/_forbidden$/, "");
    if (ERROR_MESSAGES[base]) return ERROR_MESSAGES[base];
  }
  const message =
    typeof nested?.message === "string"
      ? nested.message
      : typeof record?.message === "string"
        ? record.message
        : null;
  return message ?? fallback;
}

/** What the owner may do with one pool chip right now (mirrors the database rules). */
export function automindActions(member: WarmupPoolMember, overview: WarmupOverview) {
  const a = member.automind;
  const stillInside =
    ["enrolled", "unknown"].includes(a.status) ||
    a.stale ||
    (a.status === "error" && a.lastOperation === "remove");
  const canEnroll =
    member.active &&
    !member.inSalesRotation &&
    member.provider === "uazapi" &&
    // O orçamento de chips (trava da Salvy) só vale para chip comprado pela Salvy.
    (overview.enabled || member.salvyChip === false) &&
    overview.automindEnabled &&
    (a.status === "none" ||
      a.status === "removed" ||
      (a.status === "error" && a.lastOperation !== "remove"));
  return {
    enroll: overview.ownerCanManage && canEnroll,
    remove:
      overview.ownerCanManage && overview.automindEnabled && (stillInside || a.status === "error"),
    resolve: overview.ownerCanManage && (a.status === "unknown" || a.stale),
    release: overview.ownerCanManage && member.active && !a.released,
    unrelease: overview.ownerCanManage && a.released,
    retire: overview.ownerCanManage && member.active,
  };
}

export function readinessTone(state: AutomindState): "success" | "warning" | "danger" {
  if (state.status === "unknown" || state.status === "error" || state.stale) return "danger";
  if (state.ready) return "success";
  return "warning";
}

type InvokeResult<T> = { data: T | null; error: { message?: string } | null };

async function invoke<T>(body: Record<string, unknown>): Promise<T> {
  const { data, error } = (await supabase.functions.invoke("automind-warmup", {
    body,
  })) as InvokeResult<T>;
  if (error) {
    const context = (error as { context?: Response }).context;
    let payload: unknown = null;
    if (context && typeof context.json === "function")
      payload = await context.json().catch(() => null);
    throw new Error(warmupErrorMessage(payload, error.message ?? undefined));
  }
  if (data && typeof data === "object" && "error" in (data as Record<string, unknown>)) {
    throw new Error(warmupErrorMessage(data));
  }
  return data as T;
}

export const fetchWarmupOverview = (empresaId: string) =>
  invoke<WarmupOverview>({ action: "overview", empresaId });
export const setWarmupPool = (input: {
  empresaId: string;
  deviceId: string;
  active: boolean;
  personaName: string;
  reason: string;
}) =>
  invoke<{ member: unknown; automind: AutomindResult | null }>({ action: "pool_set", ...input });
export const enrollChipInAutomind = (empresaId: string, deviceId: string) =>
  invoke<{ automind: AutomindResult }>({ action: "enroll", empresaId, deviceId });
export type EnrollManyItem =
  | { deviceId: string; ok: true; automind: AutomindResult }
  | { deviceId: string; ok: false; code: string };

/** Vários chips de uma vez (a Edge aceita 20 por chamada; aqui vai em fatias). */
export async function enrollChipsInAutomind(
  empresaId: string,
  deviceIds: readonly string[],
): Promise<EnrollManyItem[]> {
  const out: EnrollManyItem[] = [];
  for (let i = 0; i < deviceIds.length; i += 20) {
    const { results } = await invoke<{ results: EnrollManyItem[] }>({
      action: "enroll_many",
      empresaId,
      deviceIds: deviceIds.slice(i, i + 20),
    });
    out.push(...results);
  }
  return out;
}
export const removeChipFromAutomind = (empresaId: string, deviceId: string) =>
  invoke<{ automind: AutomindResult }>({ action: "remove", empresaId, deviceId });
export const releaseChipForSales = (input: {
  empresaId: string;
  deviceId: string;
  released: boolean;
  reason: string;
}) => invoke<{ state: AutomindState }>({ action: "release", ...input });
export const setAutomindRequiredDays = (input: {
  empresaId: string;
  days: number;
  reason: string;
}) => invoke<{ requiredDays: number }>({ action: "set_days", ...input });
export const resolveAutomindUnknown = (input: {
  empresaId: string;
  deviceId: string;
  status: "enrolled" | "removed";
  reason: string;
}) => invoke<{ state: AutomindState }>({ action: "resolve", ...input });

/** One sentence for the toast after enroll/remove. */
export function automindResultMessage(result: AutomindResult): string {
  if (result.called && result.status === "enrolled")
    return "Chip aquecendo. A contagem de dias começou.";
  if (result.called && result.status === "removed") return "Chip tirado do aquecimento.";
  if (result.code && AUTOMIND_RESULT_MESSAGES[result.code])
    return AUTOMIND_RESULT_MESSAGES[result.code];
  if (!result.called) {
    return `Nada foi enviado ao aquecimento: o chip está "${AUTOMIND_STATUS_LABELS[result.status] ?? result.status}".`;
  }
  return "O aquecimento não confirmou. Confira o chip e registre antes de tentar de novo.";
}

// ------------------------------------------------- Aquecimento observado

export type WarmupObservedState = "aquecendo" | "em_disparo" | "pausado";
export type WarmupObservedAlertKind =
  | "cliente_em_aquecimento"
  | "revisar"
  | "revisar_atrasado"
  | "bloqueio"
  | "sem_trafego";

export type WarmupObservedConversation = {
  partnerPhone: string;
  lastAt: string;
  messages: number;
  lastText: string | null;
  partnerKind: "partner" | "unconfirmed";
};

export type WarmupObservedChip = {
  deviceId: string;
  name: string;
  phoneSuffix: string;
  connected: boolean;
  state: WarmupObservedState;
  automindStatus: string;
  lastDispatchAt: string | null;
  perDay: { day: string; inbound: number; outbound: number }[];
  conversations: WarmupObservedConversation[];
  alerts: { kind: WarmupObservedAlertKind; at: string | null; detail: string }[];
};

export type WarmupObservedReview = {
  id: string;
  deviceId: string;
  partnerPhone: string;
  observedAt: string;
  /** Prazo: vencido, a IA responde como cliente. */
  dueAt: string;
  /** Só o dono recebe o texto. */
  text: string | null;
  /** Sugestão da regra ou do LLM; não decide nada. */
  suggestion: "robot" | "human" | "unsure" | null;
  reason: string;
};

export type WarmupObserved = {
  enabled: boolean;
  llmEnabled: boolean;
  cycleEnabled: boolean;
  ownerCanManage: boolean;
  retentionDays: number;
  chips: WarmupObservedChip[];
  reviews: WarmupObservedReview[];
};

export type WarmupThreadMessage = {
  id: string;
  direction: "in" | "out";
  observedAt: string;
  text: string | null;
  classification: "warmup" | "review";
};

type RpcError = { code?: string; message?: string } | null;
type RpcCaller = (
  fn: string,
  args: Record<string, unknown>,
) => Promise<{ data: unknown; error: RpcError }>;

// As RPCs novas ainda não estão nos tipos gerados do banco.
const callRpc: RpcCaller = (fn, args) =>
  (supabase.rpc as unknown as RpcCaller).call(supabase, fn, args);

const MISSING_RPC_CODES = new Set(["PGRST202", "42883"]);

function observedErrorMessage(error: NonNullable<RpcError>): string {
  if (error.code === "42501") return "Só o dono pode fazer isso.";
  if (error.code === "22023") return "Dados inválidos. Confira e tente de novo.";
  return "Não foi possível concluir agora. Tente de novo.";
}

/** Devolve null quando a RPC ainda não existe no banco. */
async function observedRpc<T>(fn: string, args: Record<string, unknown>): Promise<T | null> {
  const { data, error } = await callRpc(fn, args);
  if (error) {
    if (error.code && MISSING_RPC_CODES.has(error.code)) return null;
    throw new Error(observedErrorMessage(error));
  }
  return data as T;
}

export const loadWarmupObserved = (empresaId: string) =>
  observedRpc<WarmupObserved>("eva_warmup_observed_overview", { p_empresa_id: empresaId });

export const loadWarmupThread = (empresaId: string, deviceId: string, partnerPhone: string) =>
  observedRpc<{ messages: WarmupThreadMessage[] }>("eva_warmup_observed_thread", {
    p_empresa_id: empresaId,
    p_device_id: deviceId,
    p_partner_phone: partnerPhone,
  });

export const resolveWarmupReview = (
  empresaId: string,
  observedId: string,
  as: "customer" | "warmup",
  reason: string,
) =>
  observedRpc<{ ok: boolean }>("eva_warmup_review_resolve", {
    p_empresa_id: empresaId,
    p_observed_id: observedId,
    p_as: as,
    p_reason: reason,
  });

export const setWarmupPartner = (
  empresaId: string,
  phone: string,
  kind: "partner" | "customer",
  reason: string,
) =>
  observedRpc<{ ok: boolean }>("eva_warmup_partner_set", {
    p_empresa_id: empresaId,
    p_phone: phone,
    p_kind: kind,
    p_reason: reason,
  });
