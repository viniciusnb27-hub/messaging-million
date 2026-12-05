import { supabase } from "@/integrations/supabase/client";

/**
 * Plano de chips (PR #503): owner budget + kill switch and the per-chip pipeline
 * Salvy number -> UAZAPI instance -> QR -> connected -> warm-up -> assigned.
 * Everything goes through the chip-pipeline Edge Function; the browser never
 * talks to Salvy or UAZAPI and never sends a message.
 */
export type ChipPipelineStatus =
  | "queued"
  | "number_requested"
  | "number_ready"
  | "instance_created"
  | "pairing"
  | "connected"
  | "warming"
  | "assigned"
  | "failed"
  | "cancelled";

export type ChipBudget = {
  id: string;
  productId: string;
  enabled: boolean;
  maxNumbersPerMonth: number;
  maxMonthlyCostCents: number;
  unitCostCents: number;
  defaultDailyLimit: number;
  reason: string;
  usedThisMonth: number;
  updatedAt: string;
};

export type ChipRun = {
  id: string;
  agentId: string | null;
  areaCode: string;
  displayName: string;
  dailyLimit: number;
  status: ChipPipelineStatus;
  salvyRequestId: string | null;
  inventoryItemId: string | null;
  deviceId: string | null;
  phoneSuffix: string | null;
  stepErrorCode: string | null;
  stepCount: number;
  lastStepAt: string | null;
  createdAt: string;
  updatedAt: string;
};

export type ChipPipelineOverview = {
  budget: ChipBudget | null;
  runs: ChipRun[];
  ownerCanManage: boolean;
  providerStepsEnabled: boolean;
};

export type AdvanceResult = {
  run?: ChipRun;
  runId?: string;
  status?: ChipPipelineStatus;
  waitingFor?: string;
  qrCode?: string | null;
  pairCode?: string | null;
  next?: string;
  warning?: string;
};

export const CHIP_STATUS_LABELS: Record<ChipPipelineStatus, string> = {
  queued: "Na fila (dentro do orçamento)",
  number_requested: "Número pedido à Salvy (aguarda aprovação)",
  number_ready: "Número pronto",
  instance_created: "Instância UAZAPI criada",
  pairing: "Aguardando leitura do QR no celular",
  connected: "Conectado",
  warming: "Aquecendo (fora do rodízio de venda)",
  assigned: "Pronto: no rodízio",
  failed: "Falhou",
  cancelled: "Cancelado",
};

export const CHIP_STATUS_TONE: Record<
  ChipPipelineStatus,
  "neutral" | "warning" | "success" | "danger"
> = {
  queued: "neutral",
  number_requested: "warning",
  number_ready: "neutral",
  instance_created: "neutral",
  pairing: "warning",
  connected: "success",
  warming: "success",
  assigned: "success",
  failed: "danger",
  cancelled: "neutral",
};

export const WAITING_LABELS: Record<string, string> = {
  salvy_approval_dispatch:
    "O pedido do número está na Salvy. Alguém da diretoria (pode ser você) confirma e executa em Integrações → Salvy.",
  inventory_sync:
    "O número foi criado na Salvy e ainda não entrou no inventário da Eva (sincronização a cada 15 min).",
  salvy_reconciliation:
    "A Salvy não confirmou o pedido. Faça a reconciliação em Integrações → Salvy.",
  scan_qr:
    "Leia o QR Code (ou digite o código de pareamento) no WhatsApp do celular e avance de novo.",
  agent_required:
    "Este chip não tem agente de destino. Cancele e planeje de novo escolhendo um agente.",
  warmup_days: "O chip está aquecendo. Entra no rodízio de venda depois dos dias.",
  automind_days:
    "O chip está aquecendo. Entra no rodízio de venda quando cumprir os dias (veja em Chips).",
  automind_enroll: "O chip ainda não começou a aquecer. Use “Aquecer” em Chips.",
  automind_disabled:
    "O aquecimento automático ainda não foi ligado. Ligue em Integrações ou libere o chip em Chips.",
  automind_unknown:
    "O aquecimento não confirmou. Confira o chip e registre em Chips → “Registrar conferência”.",
  automind_in_flight: "Um pedido de aquecimento está em andamento. Avance de novo em instantes.",
  automind_error: "O aquecimento recusou o pedido. Tente de novo em Chips.",
  automind_removed_early:
    "O chip saiu do aquecimento antes dos dias. Aqueça de novo ou libere para venda em Chips.",
};

const ERROR_MESSAGES: Record<string, string> = {
  chip_pipeline_owner_required: "Só o dono do EVA Flow opera o plano de chips.",
  chip_budget_rejected:
    "Orçamento recusado. Confira os valores (número e custo precisam ser maiores que zero para ligar).",
  chip_plan_rejected: "Plano recusado: orçamento desligado ou limite do mês atingido.",
  chip_pipeline_step_refused:
    "Etapa recusada: o orçamento está desligado ou este chip já terminou.",
  chip_pipeline_provider_disabled:
    "As etapas de criar o WhatsApp do chip ainda não foram liberadas pelo dono. Libere em Integrações, no cartão da Salvy.",
  chip_pipeline_salvy_request_rejected:
    "A Salvy não aceitou o pedido do número. Veja Integrações → Salvy.",
  chip_pipeline_provider_failed:
    "O provedor WhatsApp não respondeu como esperado. Tente de novo em instantes.",
  uazapi_not_configured: "A UAZAPI não está configurada no servidor.",
  salvy_not_configured: "A integração Salvy não está configurada no servidor.",
  forbidden: "Operação não autorizada para esta empresa.",
};

export function chipPipelineErrorMessage(
  payload: unknown,
  fallback = "Não foi possível concluir.",
): string {
  const record =
    payload && typeof payload === "object" ? (payload as Record<string, unknown>) : null;
  const code =
    typeof record?.code === "string"
      ? record.code
      : typeof record?.error === "string"
        ? record.error
        : null;
  if (code) {
    const base = code.replace(/_forbidden$/, "");
    if (ERROR_MESSAGES[base]) return ERROR_MESSAGES[base];
  }
  const message = typeof record?.message === "string" ? record.message : null;
  return message ?? fallback;
}

export function formatCentsBRL(cents: number): string {
  return (cents / 100).toLocaleString("pt-BR", { style: "currency", currency: "BRL" });
}

/** The next action the owner can take on a run, in their words. */
export function runActionLabel(status: ChipPipelineStatus): string | null {
  switch (status) {
    case "queued":
      return "Pedir número à Salvy";
    case "number_requested":
      return "Conferir se o número chegou";
    case "number_ready":
      return "Criar instância UAZAPI";
    case "instance_created":
      return "Gerar QR Code";
    case "pairing":
      return "Conferir conexão";
    case "connected":
      return "Colocar no rodízio";
    case "warming":
      return "Conferir aquecimento";
    default:
      return null;
  }
}

type InvokeResult<T> = { data: T | null; error: { message?: string } | null };

async function invoke<T>(body: Record<string, unknown>): Promise<T> {
  const { data, error } = (await supabase.functions.invoke("chip-pipeline", {
    body,
  })) as InvokeResult<T>;
  if (error) {
    // supabase-js hides the JSON body of non-2xx answers behind FunctionsHttpError.
    const context = (error as { context?: Response }).context;
    let payload: unknown = null;
    if (context && typeof context.json === "function") {
      payload = await context.json().catch(() => null);
    }
    throw new Error(chipPipelineErrorMessage(payload, error.message ?? undefined));
  }
  if (data && typeof data === "object" && "error" in (data as Record<string, unknown>)) {
    throw new Error(chipPipelineErrorMessage(data));
  }
  return data as T;
}

export function fetchChipPipelineOverview(empresaId: string) {
  return invoke<ChipPipelineOverview>({ action: "overview", empresaId });
}

export function setChipBudget(input: {
  empresaId: string;
  productId: string;
  enabled: boolean;
  maxNumbersPerMonth: number;
  maxMonthlyCostCents: number;
  unitCostCents: number;
  defaultDailyLimit: number;
  reason: string;
}) {
  return invoke<{ budget: ChipBudget }>({ action: "budget_set", ...input });
}

export function planChips(input: {
  empresaId: string;
  count: number;
  areaCode: string;
  agentId: string | null;
  displayPrefix?: string;
  reason: string;
}) {
  return invoke<{ runIds: string[]; usedThisMonth: number; maxNumbersPerMonth: number }>({
    action: "plan",
    ...input,
  });
}

export function cancelChipRun(empresaId: string, runId: string, reason: string) {
  return invoke<{ run: ChipRun }>({ action: "cancel", empresaId, runId, reason });
}

export function advanceChipRun(empresaId: string, runId: string) {
  return invoke<AdvanceResult>({ action: "advance", empresaId, runId });
}
