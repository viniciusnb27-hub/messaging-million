/**
 * Regras da tela Campanhas (/campaigns), sem React: status em PT-BR, abas,
 * quem pode ser arquivada, números do cartão e textos dos bloqueios do disparo.
 * O banco guarda os códigos em inglês; a tela só mostra o que o dono lê.
 */

export type CampaignKind = "whatsapp" | "email";

/** Os cinco estados que o dono pediu (mais "Com erro", que é raro). */
export type SimpleCampaignStatus =
  | "draft"
  | "scheduled"
  | "running"
  | "paused"
  | "completed"
  | "error";

export const SIMPLE_STATUS_LABEL: Record<SimpleCampaignStatus, string> = {
  draft: "Rascunho",
  scheduled: "Agendada",
  running: "Rodando",
  paused: "Pausada",
  completed: "Concluída",
  error: "Com erro",
};

export const SIMPLE_STATUS_TONE: Record<
  SimpleCampaignStatus,
  "neutral" | "info" | "success" | "warning" | "danger"
> = {
  draft: "neutral",
  scheduled: "info",
  running: "success",
  paused: "warning",
  completed: "neutral",
  error: "danger",
};

export type CampaignRow = {
  id: string;
  kind: CampaignKind;
  name: string;
  status: string;
  scheduledAt: string | null;
  createdAt: string;
  totalContacts: number;
  errorMessage?: string | null;
};

/** Código do banco → um dos estados simples. */
export function simpleStatus(
  row: Pick<CampaignRow, "kind" | "status" | "scheduledAt">,
): SimpleCampaignStatus {
  const status = row.status;
  if (status === "running" || status === "cancelling") return "running";
  if (status === "paused") return "paused";
  if (status === "completed" || status === "cancelled") return "completed";
  if (status === "error") return "error";
  if (status === "scheduled") return "scheduled";
  // WhatsApp não tem "rascunho" nem "agendada" no banco: é "pending" com ou sem data.
  if (status === "pending" || status === "draft") return row.scheduledAt ? "scheduled" : "draft";
  return "draft";
}

export function statusLabel(row: Pick<CampaignRow, "kind" | "status" | "scheduledAt">): string {
  if (row.status === "cancelled") return "Cancelada";
  return SIMPLE_STATUS_LABEL[simpleStatus(row)];
}

export type CampaignTab = "active" | "completed";

export function campaignTab(
  row: Pick<CampaignRow, "kind" | "status" | "scheduledAt">,
): CampaignTab {
  return simpleStatus(row) === "completed" ? "completed" : "active";
}

/** Só some da tela o que ainda não terminou e não está enviando agora. */
export function canArchive(row: Pick<CampaignRow, "kind" | "status">): boolean {
  if (row.kind === "whatsapp") return ["pending", "paused", "error"].includes(row.status);
  return ["draft", "scheduled", "paused"].includes(row.status);
}

export function splitByTab<T extends Pick<CampaignRow, "kind" | "status" | "scheduledAt">>(
  rows: T[],
): Record<CampaignTab, T[]> {
  const result: Record<CampaignTab, T[]> = { active: [], completed: [] };
  for (const row of rows) result[campaignTab(row)].push(row);
  // Rodando primeiro, depois pausadas, agendadas e rascunhos.
  const order: SimpleCampaignStatus[] = [
    "running",
    "paused",
    "error",
    "scheduled",
    "draft",
    "completed",
  ];
  result.active.sort((a, b) => order.indexOf(simpleStatus(a)) - order.indexOf(simpleStatus(b)));
  return result;
}

export type CampaignNumbers = {
  sent: number;
  replies: number;
  sales: number;
  total: number;
  progress: number;
};

export function campaignNumbers(
  totalContacts: number | null | undefined,
  counts?: {
    sent?: number | string | null;
    replies?: number | string | null;
    closed_customers?: number | string | null;
  },
): CampaignNumbers {
  const sent = Number(counts?.sent ?? 0) || 0;
  const total = Math.max(Number(totalContacts ?? 0) || 0, sent);
  return {
    sent,
    replies: Number(counts?.replies ?? 0) || 0,
    sales: Number(counts?.closed_customers ?? 0) || 0,
    total,
    progress: total > 0 ? Math.min(100, Math.round((sent / total) * 100)) : 0,
  };
}

export function formatCount(value: number): string {
  return value.toLocaleString("pt-BR");
}

/** Erro do banco → frase para o dono. Nunca devolve o texto cru. */
export function explainCampaignActionError(error: unknown): string {
  const message =
    error instanceof Error
      ? error.message
      : typeof error === "object" && error && "message" in error
        ? String((error as { message?: unknown }).message ?? "")
        : String(error ?? "");
  if (
    message.includes("campaign_archive_director_required") ||
    message.includes("campaign_pace_director_required")
  )
    return "Só a Diretoria pode fazer isso.";
  if (message.includes("campaign_archive_status_not_allowed"))
    return "Campanha rodando ou concluída não é arquivada. Pause antes, se for o caso.";
  if (message.includes("campaign_archive_sending_in_progress"))
    return "Há mensagens saindo agora. Espere um minuto e tente de novo.";
  if (
    message.includes("campaign_archive_invalid_request") ||
    message.includes("campaign_pace_invalid_request")
  )
    return "Confira os campos: o motivo precisa de pelo menos 4 letras.";
  if (message.includes("campaign_window_8_20")) return "O envio só pode acontecer das 8h às 20h.";
  if (message.includes("campaign_pace_requires_stopped"))
    return "Pause a campanha antes de mudar o ritmo.";
  if (message.includes("campaign_archived")) return "Esta campanha está arquivada.";
  if (message.includes("not_found") || message.includes("Campaign not found"))
    return "Campanha não encontrada (ou criada por outra pessoa).";
  if (message.includes("cannot transition")) return "A campanha já não está rodando.";
  return "Não foi possível concluir agora. Tente de novo.";
}

/** Erro ao iniciar → frase sem termo técnico (o texto do banco já vem traduzido, mas com jargão). */
export function plainLaunchError(error: unknown): string {
  const message = error instanceof Error ? error.message : String(error ?? "");
  if (/opt-outs subiram/i.test(message))
    return "Mais alguém pediu para não receber mensagens enquanto você revisava. Nada foi enviado: confira e inicie de novo.";
  if (/allowlist/i.test(message))
    return "Há números da lista que ainda não foram liberados para envio. Nada foi enviado.";
  if (/Só o dono/i.test(message)) return "Só o dono inicia campanhas. Nada foi enviado.";
  if (/desligado/i.test(message))
    return "O envio de WhatsApp está desligado nesta empresa. Nada foi enviado.";
  if (/Disparo bloqueado/i.test(message))
    return "Ainda há pontos a resolver antes de iniciar. Nada foi enviado.";
  return "Não foi possível iniciar agora. Nada foi enviado.";
}

export type ReviewCheck = {
  code: string;
  level: "block" | "warning" | "info";
  message: string;
  deviceId?: string;
};

/** Os bloqueios do disparo em linguagem do dono (o banco manda texto técnico). */
const PLAIN_CHECKS: Record<string, string> = {
  campaign_status_invalid: "A campanha não está pronta para iniciar.",
  campaign_cancelling: "O cancelamento desta campanha ainda está terminando.",
  campaign_rejected: "Esta campanha foi recusada.",
  delivery_unknown_pending:
    "Há envios sem confirmação. Confira na lista de contatos antes de seguir.",
  no_pending_contacts: "Não há contatos para enviar.",
  agent_inactive: "O atendente deste produto está desligado.",
  no_message: "Falta a mensagem da campanha.",
  no_connected_chip: "Nenhum número de WhatsApp conectado para enviar.",
  reply_scope_missing: "Um número ainda não está liberado para a Eva responder quem voltar.",
  whatsapp_effect_disabled: "O envio de WhatsApp está desligado nesta empresa.",
  reply_effect_disabled: "As respostas automáticas da Eva estão desligadas.",
  allowlist_incomplete: "Há números da lista que ainda não foram liberados para envio.",
  chip_offline: "Um número está desconectado e fica de fora do envio.",
  chip_not_assigned: "Um número não pertence a esta empresa e fica de fora.",
  chip_stage_blocked: "Um número ainda está em aquecimento e fica de fora.",
  daily_capacity_exhausted: "A cota de hoje acabou: o envio começa amanhã.",
  warmup_enabled: "Aquecimento ligado: cada contato sai só depois de 24 h.",
  outside_send_window: "Fora do horário de envio agora: começa no próximo horário.",
  optout_trend_up: "Mais pessoas pediram para sair nas últimas 24 h.",
  paused_for_optout: "A campanha parou sozinha porque muita gente pediu para sair.",
};

export function plainCheck(check: ReviewCheck): string {
  return PLAIN_CHECKS[check.code] ?? "Há um ponto a conferir antes de iniciar.";
}

/** Agrupa os avisos iguais (vários chips fora do ar viram uma linha). */
export function plainChecks(
  checks: ReviewCheck[],
): Array<ReviewCheck & { text: string; count: number }> {
  const byCode = new Map<string, ReviewCheck & { text: string; count: number }>();
  for (const check of checks) {
    const existing = byCode.get(check.code);
    if (existing) existing.count += 1;
    else byCode.set(check.code, { ...check, text: plainCheck(check), count: 1 });
  }
  const rank = { block: 0, warning: 1, info: 2 } as const;
  return [...byCode.values()].sort((a, b) => rank[a.level] - rank[b.level]);
}
