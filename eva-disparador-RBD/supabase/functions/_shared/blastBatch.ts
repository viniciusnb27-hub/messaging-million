// Regras do lote do blast-processor. Puro: sem Deno, sem rede, para o processador e os
// testes decidirem igual.
//
// Antes: cada chamada do processador enviava UM contato por campanha e devolvia. Com o
// agendador chamando a cada 60 s, a campanha ficava presa em 60 mensagens por hora,
// qualquer que fosse o número de chips e o ritmo escolhido pelo dono.
// Agora: a chamada envia vários contatos vencidos, respeitando o ritmo entre envios
// (next_attempt_at) e um orçamento de tempo menor que o timeout do agendador (30 s no
// mínimo). Se o próximo contato só vence depois do orçamento, a chamada devolve e o
// próximo tique continua.
//
// Também aqui: o que fazer quando a autorização de envio é negada. Antes o contato voltava
// para "pending" com next_attempt_at = agora e era reclamado no tique seguinte para sempre,
// sem aviso para o dono (laço infinito silencioso quando o dono da campanha não é C-level ou
// o portão de WhatsApp está desligado).

/** Orçamento de envio por chamada. O agendador espera no mínimo 30 s pela resposta. */
export const BLAST_BATCH_BUDGET_MS = 20_000;
/** Teto de contatos por chamada, mesmo com ritmo muito curto. */
export const BLAST_BATCH_MAX_CONTACTS = 25;
/** Lease da campanha: cobre o orçamento com folga, sem travar o tique seguinte. */
export const BLAST_CAMPAIGN_LEASE_SECONDS = 25;
/** Espera antes de reclamar um contato cuja autorização falhou por indisponibilidade. */
export const AUTHORIZATION_RETRY_DELAY_MS = 60_000;

export const PAUSE_CODE_AUTHORIZATION = "authorization";
export const PAUSE_CODE_MEMBERSHIP_REVOKED = "membership_revoked";

export const MESSAGE_WHATSAPP_EFFECT_DISABLED =
  "Envio de WhatsApp desligado para esta empresa (controle whatsapp). Só o dono liga.";
export const MESSAGE_OWNER_WITHOUT_ACCESS =
  "Dono da campanha sem acesso ativo à empresa; envio bloqueado.";
export const MESSAGE_CONTACT_NOT_AUTHORIZED =
  "Envio não autorizado para este contato depois de várias tentativas (dono sem permissão de C-level, número divergente ou bloqueado).";

/**
 * Quanto esperar antes do próximo contato do lote.
 * - `null`: encerra o lote (não há próximo, ou ele só vence depois do prazo).
 * - `0`: segue já.
 * - `n`: dorme n ms e segue.
 */
export function batchWaitMs(
  nextDueAt: number | null,
  now: number,
  deadline: number,
): number | null {
  if (nextDueAt === null || !Number.isFinite(nextDueAt)) return null;
  const wait = Math.max(0, nextDueAt - now);
  if (now + wait >= deadline) return null;
  return wait;
}

export type AdmissionPlan =
  | { action: "pause"; pauseCode: string; message: string }
  | { action: "release"; delayMs: number; outcome: string };

/**
 * Negativa da pré-checagem (eva_campaign_dispatch_authorize), antes de escolher chip.
 * Motivos que valem para a campanha inteira pausam com aviso; os demais soltam o contato
 * com espera, nunca com next_attempt_at = agora.
 */
export function admissionDenialPlan(reason: unknown): AdmissionPlan {
  switch (reason) {
    case "external_effect_disabled":
      return {
        action: "pause",
        pauseCode: PAUSE_CODE_AUTHORIZATION,
        message: MESSAGE_WHATSAPP_EFFECT_DISABLED,
      };
    case "owner_membership_inactive":
      return {
        action: "pause",
        pauseCode: PAUSE_CODE_MEMBERSHIP_REVOKED,
        message: MESSAGE_OWNER_WITHOUT_ACCESS,
      };
    case "campaign_not_running":
    case "campaign_missing":
      return { action: "release", delayMs: 0, outcome: "campaign_state_changed" };
    default:
      return {
        action: "release",
        delayMs: AUTHORIZATION_RETRY_DELAY_MS,
        outcome: "dispatch_not_authorized",
      };
  }
}

export type ReservationDenialPlan =
  | { action: "release"; delayMs: number }
  | { action: "error"; message: string };

/**
 * Negativa "dispatch_not_authorized" na reserva final (chip já escolhido). Vale por contato:
 * solta com espera crescente e, no teto de tentativas, marca erro e segue a campanha.
 */
export function reservationDenialPlan(
  attemptCount: number,
  maxAttempts: number,
  backoffSeconds: (attempt: number) => number,
): ReservationDenialPlan {
  if (attemptCount >= maxAttempts) {
    return { action: "error", message: MESSAGE_CONTACT_NOT_AUTHORIZED };
  }
  return { action: "release", delayMs: backoffSeconds(attemptCount) * 1000 };
}

export type BlastBatchConfig = {
  budgetMs: number;
  maxContacts: number;
  maxCampaigns: number;
};

/** Teto de campanhas running processadas por chamada (ordem: started_at). */
export const BLAST_MAX_CAMPAIGNS_PER_RUN = 10;

function clampInteger(raw: string | undefined, fallback: number, min: number, max: number): number {
  const value = Number(raw);
  if (!Number.isFinite(value) || raw === undefined || raw === "") return fallback;
  return Math.min(max, Math.max(min, Math.floor(value)));
}

/**
 * Vazão configurável sem mudar código (secrets da Edge Function):
 * - EVA_BLAST_BATCH_BUDGET_MS: tempo de envio por chamada (5 s a 25 s; padrão 20 s).
 * - EVA_BLAST_MAX_CONTACTS_PER_RUN: contatos por campanha por chamada (1 a 200; padrão 25).
 * - EVA_BLAST_MAX_CAMPAIGNS_PER_RUN: campanhas por chamada (1 a 100; padrão 10).
 * O ritmo por chip continua sendo interval_seconds ÷ chips e o teto diário por chip e a
 * reserva de 30% continuam na reserva atômica do banco; estes limites só dizem quanto
 * trabalho uma chamada pode fazer. O padrão é pequeno de propósito: o piloto começa devagar.
 */
export function resolveBlastBatchConfig(
  env: Record<string, string | undefined> = {},
): BlastBatchConfig {
  return {
    budgetMs: clampInteger(env.EVA_BLAST_BATCH_BUDGET_MS, BLAST_BATCH_BUDGET_MS, 5_000, 25_000),
    maxContacts: clampInteger(env.EVA_BLAST_MAX_CONTACTS_PER_RUN, BLAST_BATCH_MAX_CONTACTS, 1, 200),
    maxCampaigns: clampInteger(
      env.EVA_BLAST_MAX_CAMPAIGNS_PER_RUN,
      BLAST_MAX_CAMPAIGNS_PER_RUN,
      1,
      100,
    ),
  };
}

/** Lease do blast-cron (acquire_job_lease). O laço de disparos precisa terminar antes disso. */
export const BLAST_CRON_LEASE_MS = 55_000;
/** Folga reservada para responder e liberar o lease depois do último disparo. */
export const BLAST_CRON_SAFETY_MARGIN_MS = 3_000;
/** Teto por disparo: cobre o orçamento do processador (até 25 s) mais rede. */
export const BLAST_CRON_TRIGGER_TIMEOUT_MS = 30_000;
/** Abaixo disso não vale iniciar outro disparo (o processador mal começaria a enviar). */
export const BLAST_CRON_MIN_TRIGGER_MS = 5_000;

/**
 * Tempo permitido para o próximo disparo do blast-cron, ou null quando o lease está perto de
 * vencer e o disparo deve ficar para o próximo tique. Puro, para o teste decidir igual.
 */
export function blastCronTriggerTimeoutMs(startedAtMs: number, nowMs: number): number | null {
  const remaining = BLAST_CRON_LEASE_MS - BLAST_CRON_SAFETY_MARGIN_MS - (nowMs - startedAtMs);
  if (remaining < BLAST_CRON_MIN_TRIGGER_MS) return null;
  return Math.min(BLAST_CRON_TRIGGER_TIMEOUT_MS, remaining);
}
