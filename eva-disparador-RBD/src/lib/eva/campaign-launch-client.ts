import { evaRpc } from "@/integrations/supabase/rpc";

/**
 * Aprovação e disparo de campanha pelo dono (eva_campaign_launch_control_20261024).
 * Leitura, disparo e painel ao vivo passam só pelas RPCs do banco; o navegador nunca manda
 * mensagem e nada aqui liga flag ou provedor. As checagens (chip conectado, escopo de
 * resposta, opt-out, controles do dono) são feitas de novo no banco na hora do disparo.
 */

export type LaunchCheckLevel = "block" | "warning" | "info";
export type LaunchCheck = {
  code: string;
  level: LaunchCheckLevel;
  message: string;
  deviceId?: string;
};

export type LaunchReplyScope = {
  kind: "receptive" | "campaign";
  scopeId: string;
  expiresAt: string;
} | null;

export type LaunchChip = {
  deviceId: string;
  name: string | null;
  phoneNumber: string | null;
  status: string;
  provider: string | null;
  connected: boolean;
  assigned: boolean;
  stage: string | null;
  sends: boolean;
  dailyLimit: number;
  sentToday: number;
  remainingToday: number;
  replyScope: LaunchReplyScope;
};

export type SendWindow = {
  timezone?: string;
  start: string;
  end: string;
  weekdays: number[];
  openNow?: boolean;
};

export type LaunchPreview = {
  campaignId: string;
  empresaId: string;
  name: string;
  status: string;
  approvalStatus: string | null;
  pauseCode: string | null;
  agent: {
    id: string | null;
    name: string | null;
    status: string | null;
    personaName: string | null;
    companyName: string | null;
  };
  messages: string[];
  contacts: { total: number; pending: number; processing: number; sent: number; unknown: number };
  chips: LaunchChip[];
  sendingChips: number;
  intervalSeconds: number;
  paceSeconds: number;
  dailyCapacity: number;
  remainingToday: number;
  window: SendWindow;
  scheduledAt: string | null;
  optOut: { total: number; last24h: number; previous24h: number; limit: number };
  effects: { whatsappAllowed: boolean; replyAllowed: boolean; whatsappMode: string };
  lastLaunch: {
    launchedAt: string;
    actorUserId: string | null;
    optoutLimit: number;
    pausedForOptoutAt: string | null;
  } | null;
  checks: LaunchCheck[];
  blocked: boolean;
  ownerCanLaunch: boolean;
  generatedAt: string;
};

export type LaunchReceipt = {
  launchId: string;
  campaignId: string;
  status: string;
  paceSeconds: number;
  sendingChips: number;
  pendingContacts?: number;
  optoutLimit: number;
  replayed: boolean;
};

export type LiveChip = {
  deviceId: string;
  name: string | null;
  phoneNumber: string | null;
  status: string;
  connected: boolean;
  sent: number;
  replied: number;
  failed: number;
  optOut: number;
  lastSentAt: string | null;
  sentToday: number;
};

export type LiveTotals = {
  total: number;
  pending: number;
  processing: number;
  sent: number;
  replied: number;
  failed: number;
  unknown: number;
  cancelled: number;
  optOut: number;
  /** Contatos sem WhatsApp na checagem do envio (ausente em payload antigo). */
  noWhatsapp?: number;
  lastSentAt: string | null;
};

export type CampaignSegmentName = "mei" | "b2b" | "restaurante";
export type CampaignSegmentStatus = "idle" | "running" | "paused" | "completed";

/** Um segmento da campanha por cidade em `eva_campaign_live.segments`. progress vai de 0 a 100. */
export type CampaignSegmentLive = {
  segmento: CampaignSegmentName;
  status: CampaignSegmentStatus;
  total: number;
  pending: number;
  processing: number;
  sent: number;
  replied: number;
  failed: number;
  cancelled: number;
  /** Contatos sem WhatsApp na checagem do envio (ausente em payload antigo). */
  noWhatsapp?: number;
  progress: number | null;
};

export type CampaignSegmentControlResult = {
  campaignId: string;
  segments: Array<{ segmento: CampaignSegmentName; status: CampaignSegmentStatus }>;
  campaignStatus: string;
};

export type CampaignLive = {
  campaignId: string;
  name: string;
  status: string;
  pauseCode: string | null;
  errorMessage: string | null;
  startedAt: string | null;
  completedAt: string | null;
  intervalSeconds: number;
  paceSeconds: number;
  connectedChips: number;
  window: SendWindow;
  totals: LiveTotals;
  chips: LiveChip[];
  /** Só em campanha por segmentos; ausente na campanha antiga. */
  segments?: CampaignSegmentLive[];
  launch: {
    launchId: string;
    launchedAt: string;
    optoutLimit: number;
    pausedForOptoutAt: string | null;
  } | null;
  generatedAt: string;
};

export const campaignLaunchQueryKey = (campaignId: string) =>
  ["eva", "campaign-launch", campaignId] as const;
export const campaignLiveQueryKey = (campaignId: string) =>
  ["eva", "campaign-live", campaignId] as const;

const CHECK_TEXT: Record<string, string> = {
  campaign_status_invalid: "a campanha não está pronta para disparar",
  campaign_cancelling: "o cancelamento ainda está em andamento",
  campaign_rejected: "a campanha foi recusada",
  delivery_unknown_pending: "há envios sem confirmação",
  no_pending_contacts: "não há contatos pendentes",
  agent_inactive: "o agente não está ativo",
  no_message: "o agente não tem mensagem",
  no_connected_chip: "nenhum chip conectado",
  reply_scope_missing: "falta escopo de resposta em algum chip",
  whatsapp_effect_disabled: "o envio de WhatsApp está desligado",
  reply_effect_disabled: "a resposta da IA está desligada",
  allowlist_incomplete: "há números fora da allowlist",
  optout_rising: "os opt-outs subiram desde a sua revisão",
};

/** Traduz o erro do banco para o dono. Nunca devolve o texto cru do Postgres. */
export function explainLaunchError(error: unknown): string {
  const message = error instanceof Error ? error.message : String(error ?? "");
  const blocked = /campaign_launch_blocked:([a-z_,]+)/.exec(message);
  if (blocked) {
    const codes = blocked[1].split(",").filter(Boolean);
    if (codes.length === 1 && codes[0] === "optout_rising") {
      return "Os opt-outs subiram enquanto você revisava. Nada foi enviado: revise os números e aprove de novo.";
    }
    const reasons = codes.map((code) => CHECK_TEXT[code] ?? code);
    return `Disparo bloqueado: ${reasons.join("; ")}. Nada foi enviado.`;
  }
  if (message.includes("whatsapp_scope_admin_c_level_required")) {
    return "Só o dono (Diretoria no EVA Flow) aprova e dispara campanhas.";
  }
  if (message.includes("campaign_launch_access_denied")) {
    return "Você não tem acesso a esta campanha.";
  }
  if (message.includes("campaign_launch_invalid_request")) {
    return "Escreva o motivo da aprovação (de 4 a 240 caracteres).";
  }
  if (message.includes("campaign_launch_not_found")) return "Campanha não encontrada.";
  if (message.includes("dispatch is disabled")) {
    return "O envio de WhatsApp está desligado para esta empresa. Nada foi enviado.";
  }
  if (message.includes("allowlist rejected campaign")) {
    return "Há números da campanha fora da allowlist. Nada foi enviado.";
  }
  return "Não foi possível concluir. Nada foi enviado.";
}

function toError(error: { message?: string; details?: string } | null): Error {
  return new Error(explainLaunchError(new Error(error?.message ?? "")));
}

export async function fetchLaunchPreview(campaignId: string): Promise<LaunchPreview> {
  const { data, error } = await evaRpc("eva_campaign_launch_preview", {
    p_campaign_id: campaignId,
  });
  if (error) throw toError(error);
  return data as LaunchPreview;
}

export async function launchCampaign(input: {
  campaignId: string;
  expectedOptouts: number;
  reason: string;
}): Promise<LaunchReceipt> {
  const { data, error } = await evaRpc("eva_campaign_launch", {
    p_campaign_id: input.campaignId,
    p_expected_optouts: input.expectedOptouts,
    p_reason: input.reason.trim(),
  });
  if (error) throw toError(error);
  return data as LaunchReceipt;
}

export async function fetchCampaignLive(campaignId: string): Promise<CampaignLive> {
  const { data, error } = await evaRpc("eva_campaign_live", { p_campaign_id: campaignId });
  if (error) throw toError(error);
  return data as CampaignLive;
}

/** Inicia ou pausa um segmento (ou "all" para os três). As travas do disparo valem no banco. */
export async function controlCampaignSegment(
  campaignId: string,
  segmento: CampaignSegmentName | "all",
  action: "start" | "pause",
): Promise<CampaignSegmentControlResult> {
  const { data, error } = await evaRpc("eva_campaign_segment_control", {
    p_campaign_id: campaignId,
    p_segmento: segmento,
    p_action: action,
  });
  if (error) throw toError(error);
  return data as CampaignSegmentControlResult;
}

export function blockingChecks(preview: Pick<LaunchPreview, "checks">): LaunchCheck[] {
  return preview.checks.filter((check) => check.level === "block");
}

/** O dono pode apertar o botão: é o dono, nada bloqueia e o banco concorda. */
export function canLaunch(preview: LaunchPreview): boolean {
  return preview.ownerCanLaunch && !preview.blocked && blockingChecks(preview).length === 0;
}

/** Onde o dono resolve cada bloqueio, quando a solução fica em outra tela. */
export function checkActionHref(check: LaunchCheck): string | null {
  if (check.code === "chip_offline" && check.deviceId) {
    return `/devices?reconectar=${encodeURIComponent(check.deviceId)}`;
  }
  if (
    check.code === "reply_scope_missing" ||
    check.code === "reply_effect_disabled" ||
    check.code === "allowlist_incomplete"
  ) {
    return "/integracoes";
  }
  if (check.code === "no_connected_chip") return "/devices";
  return null;
}

export function formatDuration(totalSeconds: number): string {
  const seconds = Math.max(0, Math.round(totalSeconds));
  if (seconds < 60) return `${seconds} s`;
  const minutes = Math.floor(seconds / 60);
  const rest = seconds % 60;
  if (minutes < 60) return rest ? `${minutes} min ${rest} s` : `${minutes} min`;
  const hours = Math.floor(minutes / 60);
  const mins = minutes % 60;
  if (hours < 24) return mins ? `${hours} h ${mins} min` : `${hours} h`;
  const days = Math.floor(hours / 24);
  const h = hours % 24;
  return h ? `${days} d ${h} h` : `${days} d`;
}

/** "1 a cada 90 s" — o ritmo da campanha inteira (cada chip segue o intervalo do dono). */
export function describePace(paceSeconds: number, intervalSeconds: number, chips: number): string {
  const perChip = `${formatDuration(intervalSeconds)} por chip`;
  if (chips <= 1) return `1 mensagem a cada ${formatDuration(paceSeconds)} (${perChip})`;
  return `1 mensagem a cada ${formatDuration(paceSeconds)} (${chips} chips, ${perChip})`;
}

// Brasília não tem horário de verão desde 2019: UTC-3 fixo.
const SAO_PAULO_OFFSET_MS = -3 * 60 * 60 * 1000;
const DAY_MS = 24 * 60 * 60 * 1000;

function minutesOf(hhmm: string, fallback: number): number {
  const match = /^(\d{1,2}):(\d{2})/.exec(hhmm ?? "");
  if (!match) return fallback;
  return Number(match[1]) * 60 + Number(match[2]);
}

/**
 * Quando a última mensagem sai: um contato por `paceSeconds`, só dentro da janela de envio
 * (horário de Brasília, dias ISO 1=segunda..7=domingo), no máximo `remainingToday` hoje e
 * `dailyCapacity` por dia depois. Null quando nada pode sair (sem chip ou sem cota).
 */
export function estimateFinish(input: {
  pending: number;
  paceSeconds: number;
  remainingToday: number;
  dailyCapacity: number;
  window: Pick<SendWindow, "start" | "end" | "weekdays">;
  now?: Date;
  startAt?: Date | null;
}): Date | null {
  const now = input.now ?? new Date();
  if (input.pending <= 0) return now;
  if (!(input.paceSeconds > 0) || input.dailyCapacity <= 0) return null;
  const paceMs = input.paceSeconds * 1000;
  const startMinutes = minutesOf(input.window.start, 9 * 60);
  const endMinutes = minutesOf(input.window.end, 18 * 60);
  const weekdays = input.window.weekdays?.length ? input.window.weekdays : [1, 2, 3, 4, 5];
  if (endMinutes <= startMinutes) return null;

  const begin = input.startAt && input.startAt > now ? input.startAt : now;
  // Trabalha no "relógio de Brasília" (ms deslocados) e converte de volta no fim.
  let cursor = begin.getTime() + SAO_PAULO_OFFSET_MS;
  let remaining = input.pending;
  let cap = Math.max(0, input.remainingToday);
  for (let day = 0; day < 120; day += 1) {
    const dayStart = Math.floor(cursor / DAY_MS) * DAY_MS;
    const isoDow = new Date(dayStart).getUTCDay() || 7;
    if (weekdays.includes(isoDow) && cap > 0) {
      const windowStart = dayStart + startMinutes * 60_000;
      const windowEnd = dayStart + endMinutes * 60_000;
      const first = Math.max(cursor, windowStart);
      if (first < windowEnd) {
        const slots = Math.floor((windowEnd - 1 - first) / paceMs) + 1;
        const sent = Math.min(remaining, cap, slots);
        remaining -= sent;
        if (remaining === 0) return new Date(first + (sent - 1) * paceMs - SAO_PAULO_OFFSET_MS);
      }
    }
    cursor = dayStart + DAY_MS;
    cap = input.dailyCapacity;
  }
  return null;
}

export function formatFinish(finish: Date | null, now: Date = new Date()): string {
  if (!finish) return "sem previsão (nenhum chip ou cota disponível)";
  const time = finish.toLocaleTimeString("pt-BR", {
    timeZone: "America/Sao_Paulo",
    hour: "2-digit",
    minute: "2-digit",
  });
  const dayKey = (date: Date) =>
    date.toLocaleDateString("pt-BR", { timeZone: "America/Sao_Paulo" });
  if (dayKey(finish) === dayKey(now)) return `hoje às ${time}`;
  if (dayKey(finish) === dayKey(new Date(now.getTime() + DAY_MS))) return `amanhã às ${time}`;
  return `${finish.toLocaleDateString("pt-BR", {
    timeZone: "America/Sao_Paulo",
    day: "2-digit",
    month: "2-digit",
  })} às ${time}`;
}

export function previewFinish(preview: LaunchPreview, now: Date = new Date()): Date | null {
  return estimateFinish({
    pending: preview.contacts.pending,
    paceSeconds: preview.paceSeconds,
    remainingToday: preview.remainingToday,
    dailyCapacity: preview.dailyCapacity,
    window: preview.window,
    startAt: preview.scheduledAt ? new Date(preview.scheduledAt) : null,
    now,
  });
}

/** A mensagem como o contato vai ver, com um nome de exemplo no lugar das variáveis. */
export function renderMessagePreview(
  template: string,
  agent: Pick<LaunchPreview["agent"], "personaName" | "companyName">,
  contactName = "Maria",
): string {
  return template
    .replace(/\{\{nome_contato\}\}/g, contactName)
    .replace(/\{\{nome_agente\}\}/g, agent.personaName?.trim() || "")
    .replace(/\{\{empresa\}\}/g, agent.companyName?.trim() || "");
}

/** Uma frase para a confirmação: o que sai, para quantos, por onde, em que ritmo, até quando. */
export function launchSummary(preview: LaunchPreview, now: Date = new Date()): string {
  const chips = preview.chips.filter((chip) => chip.sends);
  const names = chips.map((chip) => chip.name ?? "chip sem nome").join(", ");
  return [
    `${preview.contacts.pending} contato(s)`,
    `por ${chips.length} chip(s)${names ? ` (${names})` : ""}`,
    describePace(preview.paceSeconds, preview.intervalSeconds, preview.sendingChips),
    `término previsto ${formatFinish(previewFinish(preview, now), now)}`,
  ].join(" · ");
}

export function replyScopeLabel(scope: LaunchReplyScope): string {
  if (!scope) return "Sem escopo de resposta";
  const until = new Date(scope.expiresAt).toLocaleDateString("pt-BR", {
    timeZone: "America/Sao_Paulo",
    day: "2-digit",
    month: "2-digit",
  });
  return scope.kind === "campaign"
    ? `IA responde esta campanha até ${until}`
    : `Atendimento receptivo até ${until}`;
}

export type LiveSummary = {
  progress: number;
  replyRate: number;
  optOutRate: number;
  remaining: number;
  finish: Date | null;
};

export function summarizeLive(live: CampaignLive, now: Date = new Date()): LiveSummary {
  const totals = live.totals;
  const done = totals.sent + totals.failed + totals.cancelled;
  const remaining = totals.pending + totals.processing;
  const progress = totals.total > 0 ? Math.min(100, Math.round((done / totals.total) * 100)) : 0;
  const rate = (value: number) => (totals.sent > 0 ? Math.round((value / totals.sent) * 100) : 0);
  const finish =
    live.status === "running" && live.connectedChips > 0
      ? estimateFinish({
          pending: remaining,
          paceSeconds: live.paceSeconds,
          remainingToday: Number.MAX_SAFE_INTEGER,
          dailyCapacity: Number.MAX_SAFE_INTEGER,
          window: live.window,
          now,
        })
      : null;
  return {
    progress,
    replyRate: rate(totals.replied),
    optOutRate: rate(totals.optOut),
    remaining,
    finish,
  };
}
