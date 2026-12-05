import { evaRpc } from "@/integrations/supabase/rpc";
import type { Stage } from "@/components/crm/types";

/**
 * Funil único da MobiMedical (migrations 20261026910000 e 20261026910100).
 * As etapas com `funnel_key` seguem o status do cliente; este módulo só decide o que a tela
 * faz ao soltar um lead numa etapa. A regra de verdade está no banco (guarda em crm_leads e
 * public.eva_funil_acao_etapa): a tela recusa antes só para responder mais rápido.
 */
export type FunnelKey =
  | "NOVO_LEAD"
  | "EM_CONTATO"
  | "QUALIFICADO"
  | "PROPOSTA"
  | "COM_VENDEDOR"
  | "DEGUSTACAO"
  // Funil de 13 etapas (20261031233000, flag eva.funnel_13_stages): "Degustação realizada".
  | "DEGUSTACAO_REALIZADA"
  | "AGUARDANDO_PAGAMENTO"
  | "CLIENTE_ATIVO"
  | "CORTESIA"
  | "EM_ATRASO"
  | "SUSPENSO"
  | "CANCELADO"
  | "PERDIDO";
export type FunnelBlock = "VENDA" | "CLIENTES" | "ENCERRADOS";
export type FunnelMode = "LIVRE" | "ACAO" | "AUTOMATICA";
export type FunnelAction = "DEGUSTACAO" | "CORTESIA" | "CANCELADO";

export const FUNNEL_BLOCKS: ReadonlyArray<{ block: FunnelBlock; label: string }> = [
  { block: "VENDA", label: "Venda" },
  { block: "CLIENTES", label: "Clientes" },
  { block: "ENCERRADOS", label: "Encerrados" },
];

export const FUNNEL_LOCK_HINT = "Muda sozinha pelo pagamento";

export function isFunnelStage(stage: Pick<Stage, "funnel_key">) {
  return Boolean(stage.funnel_key);
}

export function isFunnelPipeline(stages: ReadonlyArray<Pick<Stage, "funnel_key">>) {
  return stages.some(isFunnelStage);
}

export function isLockedStage(stage: Pick<Stage, "funnel_mode">) {
  return stage.funnel_mode === "AUTOMATICA";
}

/** Agrupa as etapas nos 3 blocos, na ordem da posição. Etapa sem bloco vai para o fim. */
export function groupStagesByBlock<T extends Pick<Stage, "funnel_block" | "position">>(
  stages: ReadonlyArray<T>,
) {
  const ordered = [...stages].sort((a, b) => a.position - b.position);
  const groups = FUNNEL_BLOCKS.map(({ block, label }) => ({
    block: block as FunnelBlock | null,
    label,
    stages: ordered.filter((stage) => stage.funnel_block === block),
  })).filter((group) => group.stages.length > 0);
  const rest = ordered.filter(
    (stage) => !FUNNEL_BLOCKS.some(({ block }) => block === stage.funnel_block),
  );
  if (rest.length) groups.push({ block: null, label: "Outras etapas", stages: rest });
  return groups;
}

export type FunnelDropDecision =
  | { kind: "livre" }
  | { kind: "acao"; action: FunnelAction }
  | { kind: "bloqueada"; message: string };

/** O que acontece ao soltar um lead nesta etapa. */
export function funnelDropDecision(
  stage: Pick<Stage, "name" | "funnel_key" | "funnel_mode">,
  options: { isDiretoria: boolean },
): FunnelDropDecision {
  if (!stage.funnel_key) return { kind: "livre" };
  if (stage.funnel_mode === "AUTOMATICA") {
    return {
      kind: "bloqueada",
      message: `A etapa "${stage.name}" muda sozinha pelo pagamento. Não dá para mover à mão.`,
    };
  }
  if (stage.funnel_mode === "ACAO") {
    const action = stage.funnel_key as FunnelAction;
    if ((action === "CORTESIA" || action === "CANCELADO") && !options.isDiretoria) {
      return {
        kind: "bloqueada",
        message:
          action === "CORTESIA"
            ? "Só a Diretoria concede cortesia."
            : "Só a Diretoria cancela um cliente.",
      };
    }
    return { kind: "acao", action };
  }
  return { kind: "livre" };
}

export const FUNNEL_ACTION_COPY: Record<
  FunnelAction,
  { title: string; description: string; confirm: string; requiresConfirmation: boolean }
> = {
  DEGUSTACAO: {
    title: "Iniciar degustação",
    description:
      "Concede a degustação pelas regras de hoje (1 consulta grátis). O lead vai para Degustação quando ela estiver ativa.",
    confirm: "Iniciar degustação",
    requiresConfirmation: false,
  },
  CORTESIA: {
    title: "Conceder cortesia",
    description:
      "A Diretoria concede 30 dias de cortesia. O cliente não recebe cobrança enquanto durar.",
    confirm: "Conceder cortesia",
    requiresConfirmation: false,
  },
  CANCELADO: {
    title: "Cancelar cliente",
    description:
      "O cancelamento corta o acesso na hora e o cliente deixa de receber cobrança e mensagens.",
    confirm: "Cancelar cliente",
    requiresConfirmation: true,
  },
};

const ERROR_COPY: Record<string, string> = {
  clinic_degustacao_disabled: "A degustação está desligada para esta empresa.",
  clinic_degustacao_reason_required: "Escreva o motivo (de 3 a 500 caracteres).",
  clinic_degustacao_grantor_denied: "Você não pode conceder degustação.",
  clinic_courtesy_disabled: "A cortesia está desligada para esta empresa.",
  clinic_courtesy_reason_required: "Escreva o motivo (de 3 a 500 caracteres).",
  patient_principal_access_denied: "Só a Diretoria pode fazer isso.",
  "Commercial authority lead outside actor scope": "Este lead não está na sua carteira.",
};

const SKIP_COPY: Record<string, string> = {
  ALREADY_PAGANTE: "Este contato já é cliente pagante; a degustação não foi concedida.",
  ALREADY_ATRASADO: "Este contato é cliente em atraso; a degustação não foi concedida.",
  ALREADY_CONTRACT: "Este contato já tem contrato; a degustação não foi concedida.",
  FORMER_CUSTOMER: "Este contato já foi cliente; a degustação não foi concedida.",
};

export function describeFunnelError(error: { message?: string } | null | undefined) {
  const message = error?.message?.trim() ?? "";
  if (ERROR_COPY[message]) return ERROR_COPY[message];
  if (/[ãõçéêáíóú]/i.test(message) || /\b(não|etapa|contato|cliente)\b/i.test(message)) {
    return message;
  }
  return "Não foi possível mudar a etapa agora. Tente de novo.";
}

export function describeFunnelResult(result: unknown) {
  const data = (result ?? {}) as { resultado?: { outcome?: string; skipReason?: string } };
  const skip = data.resultado?.outcome === "SKIPPED" ? data.resultado.skipReason : undefined;
  if (skip) return { ok: false, message: SKIP_COPY[skip] ?? "A ação não foi aplicada." };
  return { ok: true, message: "Pronto. A etapa segue o status do cliente." };
}

export function runFunnelAction(
  leadId: string,
  action: FunnelAction,
  reason: string,
  confirm: boolean,
) {
  return evaRpc("eva_funil_acao_etapa", {
    p_lead: leadId,
    p_etapa: action,
    p_motivo: reason.trim(),
    p_confirmar: confirm,
  });
}

export function reconcileFunnel(empresaId: string) {
  return evaRpc("eva_funil_reconciliar", { p_empresa: empresaId, p_after: null, p_limit: 500 });
}

/**
 * Prévia do cancelamento pela Diretoria (`public.eva_diretoria_cancel_plan_quote`, 20261028290000):
 * a multa da fidelidade pela regra, para onde ela vai e até quando o cliente tem acesso.
 * Nada é gravado.
 */
export type DiretoriaCancelQuote = {
  fineCents: number;
  canWaive: boolean;
  /** SEM_MULTA, ASAAS (cobrança automática) ou CONFERENCIA (fica pendente para o financeiro). */
  fineDestination: "SEM_MULTA" | "ASAAS" | "CONFERENCIA";
  remainingMonths: number | null;
  accessUntil: string | null;
  canCancel: boolean;
};

export async function fetchDiretoriaCancelQuote(empresaId: string, leadId: string) {
  const { data, error } = await evaRpc("eva_diretoria_cancel_plan_quote", {
    p_empresa: empresaId,
    p_lead_or_contract: leadId,
  });
  if (error) return { quote: null, error };
  const raw = (data ?? {}) as Record<string, unknown>;
  const destination = String(raw.fineDestination ?? "SEM_MULTA");
  const quote: DiretoriaCancelQuote = {
    fineCents: Number(raw.fineCents ?? 0) || 0,
    canWaive: raw.canWaive === true,
    fineDestination:
      destination === "ASAAS" || destination === "CONFERENCIA" ? destination : "SEM_MULTA",
    remainingMonths: raw.remainingMonths == null ? null : Number(raw.remainingMonths),
    accessUntil: typeof raw.accessUntil === "string" ? raw.accessUntil : null,
    canCancel: raw.canCancel !== false,
  };
  return { quote, error: null };
}

/** Decisão da Diretoria sobre a multa, quando a prévia mostra multa. */
export type DiretoriaFineDecision = { charge: boolean; waiveReason: string };

/**
 * Cancelamento pela Diretoria: a mesma RPC do funil, `public.eva_funil_acao_etapa(p_lead, 'CANCELADO',
 * p_motivo, true, p_cobrar_multa, p_motivo_dispensa)`. Sem decisão, o banco recusa o cliente que
 * tem multa (nunca cobra sem a Diretoria ver a prévia). Se a função não existir no banco, o
 * resultado é `unavailable` e a tela mostra uma mensagem clara.
 */
export const DIRETORIA_CANCEL_UNAVAILABLE =
  "O cancelamento pela Diretoria ainda não está disponível. Hoje o cliente cancela pelo portal; a etapa muda sozinha quando isso acontecer.";

export async function runDiretoriaCancel(
  leadId: string,
  reason: string,
  fine: DiretoriaFineDecision | null = null,
) {
  const result = await evaRpc("eva_funil_acao_etapa", {
    p_lead: leadId,
    p_etapa: "CANCELADO",
    p_motivo: reason.trim(),
    p_confirmar: true,
    p_cobrar_multa: fine ? fine.charge : null,
    p_motivo_dispensa: fine && !fine.charge ? fine.waiveReason.trim() : null,
  });
  const message = result.error?.message ?? "";
  const code = (result.error as { code?: string } | null)?.code;
  if (code === "PGRST202" || /could not find the function/i.test(message)) {
    return { data: null, error: null, unavailable: true as const };
  }
  return { data: result.data, error: result.error, unavailable: false as const };
}

/** Mensagem do cancelamento pela Diretoria conforme o que aconteceu com a multa. */
export function describeDiretoriaCancelResult(result: unknown) {
  const multa = (result as { resultado?: { multa?: string } } | null)?.resultado?.multa;
  if (multa === "RETIDA_FLAG") {
    return "Cliente cancelado. A multa ficou pendente para o financeiro conferir antes de cobrar.";
  }
  if (multa === "NA_FILA") return "Cliente cancelado. A multa vai para cobrança por PIX.";
  if (multa === "DISPENSADA") return "Cliente cancelado, com a multa dispensada.";
  return "Cliente cancelado. A etapa segue o status.";
}
