import { useMemo } from "react";
import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { rawRpc } from "@/integrations/supabase/rpc";
import { useAuthStore } from "@/stores/authStore";
import { metaDoVendedorCents, percentualDaMeta } from "@/lib/eva/franquia-telas";
import { useFranquiaTelasUnificadas } from "@/hooks/useFranquiaTelasUnificadas";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import type {
  EvaSellerActionQueue,
  EvaSellerActionQueueItem,
  EvaSellerWorkspaceSummary,
} from "@/lib/eva/v11/read-models";
import {
  describeCaptured,
  describePayment,
  fetchHandoffBriefs,
  type HandoffBrief,
} from "@/lib/eva/seller-handoff-client";
import { fetchAgenda, fetchTeamRanking, type AgendaItem } from "@/lib/eva/seller-tools-client";
import {
  RPC,
  TODAY_QUEUE_KEYS,
  VENDER_PRODUCT_CODES,
  postsaleQueueSchema,
  type LeadCardModel,
  type LeadCardPrimaryAction,
  type PostsaleQueueItem,
  type TodayQueueKey,
  type VenderProductCode,
} from "@/lib/eva/vender/contract";
import { endOfSaoPauloDay } from "@/lib/eva/vender/next-action";

export type TodayQueues = Record<TodayQueueKey, LeadCardModel[]>;

export const TODAY_QUEUE_LABEL: Record<TodayQueueKey, string> = {
  transferred: "Transferidos pela IA",
  due: "Para agora",
  postsale: "Pós-venda",
  cooling: "Esfriando",
};

/** Dias sem contato para um lead entrar em "Esfriando". */
export const COOLING_AFTER_DAYS = 3;

export type SellerTransfer = {
  id: string;
  contact_name: string;
  contact_number: string | null;
  conversation_id: string | null;
  updated_at: string;
};

export type BuildTodayQueuesInput = {
  actionItems: readonly EvaSellerActionQueueItem[];
  transfers: readonly SellerTransfer[];
  briefs?: ReadonlyMap<string, HandoffBrief>;
  agenda?: readonly AgendaItem[];
  postsale?: readonly PostsaleQueueItem[];
  now?: Date;
};

export function emptyTodayQueues(): TodayQueues {
  return { transferred: [], due: [], postsale: [], cooling: [] };
}

export function toProductCode(value: string | null | undefined): VenderProductCode | null {
  const upper = (value ?? "").toUpperCase();
  return (VENDER_PRODUCT_CODES as readonly string[]).includes(upper)
    ? (upper as VenderProductCode)
    : null;
}

/** "há 12 min", "há 3 h", "há 2 dias". */
export function formatAgo(iso: string | null | undefined, now: Date = new Date()): string {
  if (!iso) return "";
  const ms = now.getTime() - new Date(iso).getTime();
  if (!Number.isFinite(ms) || ms < 0) return "agora";
  const minutes = Math.floor(ms / 60_000);
  if (minutes < 1) return "agora";
  if (minutes < 60) return `há ${minutes} min`;
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return `há ${hours} h`;
  const days = Math.floor(hours / 24);
  return `há ${days} ${days === 1 ? "dia" : "dias"}`;
}

/** "hoje, 15:00" / "amanhã, 09:00" / "10/11, 09:00" em São Paulo. */
export function formatDue(iso: string | null | undefined, now: Date = new Date()): string {
  if (!iso) return "";
  const date = new Date(iso);
  if (!Number.isFinite(date.getTime())) return "";
  const opts = { timeZone: "America/Sao_Paulo" } as const;
  const dayOf = (d: Date) => d.toLocaleDateString("pt-BR", opts);
  const time = date.toLocaleTimeString("pt-BR", { ...opts, hour: "2-digit", minute: "2-digit" });
  const tomorrow = new Date(now.getTime() + 24 * 60 * 60 * 1000);
  if (dayOf(date) === dayOf(now)) return `hoje, ${time}`;
  if (dayOf(date) === dayOf(tomorrow)) return `amanhã, ${time}`;
  const short = date.toLocaleDateString("pt-BR", { ...opts, day: "2-digit", month: "2-digit" });
  return `${short}, ${time}`;
}

function primaryFromBrief(
  brief: HandoffBrief | undefined,
  card: { conversationId: string | null; contactNumber: string | null },
): LeadCardPrimaryAction {
  if (brief?.proposal?.status === "DRAFT") return "send_proposal";
  if (brief?.proposal && brief.payment?.firstInstallmentStatus === "overdue") return "collect";
  if (card.conversationId) return "reply";
  if (card.contactNumber) return "call";
  return "open";
}

function briefHint(brief: HandoffBrief | undefined): string {
  if (!brief) return "";
  const parts = [...describeCaptured(brief.captured)].slice(0, 2);
  if (brief.proposal) parts.push(describePayment(brief).label);
  return parts.length > 0 ? ` ${parts.join(" · ")}.` : "";
}

/** Atrasadas primeiro (mais antigas no topo), depois por horário; sem horário vai ao fim. */
function byDue(a: LeadCardModel, b: LeadCardModel): number {
  const ta = a.dueAt ? new Date(a.dueAt).getTime() : Number.POSITIVE_INFINITY;
  const tb = b.dueAt ? new Date(b.dueAt).getTime() : Number.POSITIVE_INFINITY;
  return ta - tb;
}

/**
 * Monta as 4 filas do Hoje. Só pendente: lead que não está ativo não entra. Um lead aparece
 * em uma só fila entre Transferidos, Para agora e Esfriando (nessa ordem de prioridade);
 * Pós-venda é separada porque trata de cliente que já comprou.
 */
export function buildTodayQueues(input: BuildTodayQueuesInput): TodayQueues {
  const now = input.now ?? new Date();
  const nowMs = now.getTime();
  const endOfToday = endOfSaoPauloDay(now).getTime();
  const briefs = input.briefs;
  const queues = emptyTodayQueues();
  const taken = new Set<string>();

  const active = input.actionItems.filter(
    (item) => !item.lifecycleStatus || item.lifecycleStatus === "active",
  );
  const actionById = new Map(active.map((item) => [item.leadId, item]));

  // 1. Transferidos pela IA, ainda sem próxima ação.
  for (const transfer of input.transfers) {
    if (taken.has(transfer.id)) continue;
    taken.add(transfer.id);
    const brief = briefs?.get(transfer.id);
    const item = actionById.get(transfer.id);
    const conversationId = transfer.conversation_id ?? item?.conversationId ?? null;
    queues.transferred.push({
      leadId: transfer.id,
      contactName: transfer.contact_name,
      contactNumber: transfer.contact_number,
      productCode: null,
      stageName: item?.stage.name ?? null,
      queue: "transferred",
      primaryAction: primaryFromBrief(brief, {
        conversationId,
        contactNumber: transfer.contact_number,
      }),
      reason: `A IA passou a conversa para você ${formatAgo(transfer.updated_at, now)}.${briefHint(brief)}`,
      dueAt: null,
      conversationId,
      unread: 0,
    });
  }
  queues.transferred.sort(
    (a, b) =>
      (a.conversationId ? 0 : 1) - (b.conversationId ? 0 : 1) || a.leadId.localeCompare(b.leadId),
  );

  // 2. Para agora: próxima ação vencida ou marcada para hoje (fila + agenda).
  const dueOf = new Map<string, { at: string; note: string | null; agenda: boolean }>();
  for (const item of active) {
    if (!item.nextActionAt) continue;
    const at = new Date(item.nextActionAt).getTime();
    if (Number.isFinite(at) && at <= endOfToday) {
      dueOf.set(item.leadId, { at: item.nextActionAt, note: null, agenda: false });
    }
  }
  for (const entry of input.agenda ?? []) {
    if (entry.status !== "open") continue;
    const at = new Date(entry.dueAt).getTime();
    if (!Number.isFinite(at) || at > endOfToday) continue;
    const current = dueOf.get(entry.leadId);
    if (!current || at < new Date(current.at).getTime()) {
      dueOf.set(entry.leadId, { at: entry.dueAt, note: entry.note, agenda: true });
    }
  }
  for (const [leadId, due] of dueOf) {
    if (taken.has(leadId)) continue;
    const item = actionById.get(leadId);
    const agendaEntry = (input.agenda ?? []).find((entry) => entry.leadId === leadId);
    if (!item && !agendaEntry) continue;
    taken.add(leadId);
    const brief = briefs?.get(leadId);
    const overdue = new Date(due.at).getTime() < nowMs;
    const conversationId = item?.conversationId ?? brief?.conversationId ?? null;
    const contactNumber = item?.contactNumber ?? null;
    const when = overdue
      ? `Atrasada desde ${formatDue(due.at, now)}.`
      : `Marcada para ${formatDue(due.at, now)}.`;
    queues.due.push({
      leadId,
      contactName: item?.contactName ?? agendaEntry?.contactName ?? "Lead sem nome",
      contactNumber,
      productCode: null,
      stageName: item?.stage.name ?? null,
      queue: "due",
      primaryAction: primaryFromBrief(brief, { conversationId, contactNumber }),
      reason: due.note ? `${when} ${due.note}` : `${when}${briefHint(brief)}`,
      dueAt: due.at,
      conversationId,
      unread: 0,
    });
  }
  queues.due.sort(byDue);

  // 3. Pós-venda (RPC ainda pode não existir: a lista chega vazia).
  for (const entry of input.postsale ?? []) {
    const primary: LeadCardPrimaryAction =
      entry.reason === "pix_overdue_3d"
        ? "collect"
        : entry.reason === "renewal_30d"
          ? "open"
          : "call";
    const item = actionById.get(entry.leadId);
    queues.postsale.push({
      leadId: entry.leadId,
      contactName: entry.contactName,
      contactNumber: item?.contactNumber ?? null,
      productCode: toProductCode(entry.productCode),
      stageName: item?.stage.name ?? null,
      queue: "postsale",
      primaryAction: primary === "call" && !item?.contactNumber ? "open" : primary,
      reason: entry.detail,
      dueAt: entry.dueAt,
      conversationId: item?.conversationId ?? null,
      unread: 0,
    });
  }
  queues.postsale.sort(byDue);

  // 4. Esfriando: sem próxima ação marcada (os parados há mais tempo vão ao topo).
  const coolingMs = COOLING_AFTER_DAYS * 24 * 60 * 60 * 1000;
  for (const item of active) {
    if (taken.has(item.leadId) || item.nextActionAt) continue;
    const updated = new Date(item.updatedAt).getTime();
    const stale = Number.isFinite(updated) && nowMs - updated >= coolingMs;
    taken.add(item.leadId);
    queues.cooling.push({
      leadId: item.leadId,
      contactName: item.contactName,
      contactNumber: item.contactNumber,
      productCode: null,
      stageName: item.stage.name,
      queue: "cooling",
      primaryAction: item.conversationId ? "reply" : item.contactNumber ? "call" : "open",
      reason: stale
        ? `Sem próxima ação e sem contato ${formatAgo(item.updatedAt, now)}.`
        : "Sem próxima ação marcada.",
      dueAt: null,
      conversationId: item.conversationId,
      unread: 0,
    });
  }
  queues.cooling.sort(
    (a, b) =>
      new Date(actionById.get(a.leadId)?.updatedAt ?? 0).getTime() -
      new Date(actionById.get(b.leadId)?.updatedAt ?? 0).getTime(),
  );

  return queues;
}

export function countTodayQueues(queues: TodayQueues): number {
  return TODAY_QUEUE_KEYS.reduce((sum, key) => sum + queues[key].length, 0);
}

/** Pós-venda: se a RPC faltar, falhar ou vier desligada, a fila some sem erro. */
export async function fetchPostsaleQueue(
  empresaId: string,
): Promise<{ enabled: boolean; items: PostsaleQueueItem[] }> {
  try {
    const { data, error } = await rawRpc(RPC.postsaleQueue, { p_empresa_id: empresaId });
    if (error) return { enabled: false, items: [] };
    const parsed = postsaleQueueSchema.safeParse(data);
    if (!parsed.success || !parsed.data.enabled) return { enabled: false, items: [] };
    return parsed.data;
  } catch {
    return { enabled: false, items: [] };
  }
}

export type UseTodayQueuesResult = {
  queues: TodayQueues;
  /** Itens crus da fila de ações, para os diálogos de etapa, valor e linha do tempo. */
  actionItems: EvaSellerActionQueueItem[];
  postsaleEnabled: boolean;
  isLoading: boolean;
  isError: boolean;
  refetch: () => void;
};

/** Junta as fontes reais do vendedor e devolve as 4 filas em `LeadCardModel`. */
export function useTodayQueues(empresaId: string | null | undefined): UseTodayQueuesResult {
  const userId = useAuthStore((state) => state.user?.id);
  const enabled = Boolean(empresaId && userId);

  const actions = useEvaV11ReadModel<EvaSellerActionQueue>({
    name: "eva_seller_action_queue",
    args: { p_empresa_id: empresaId, p_limit: 50 },
    enabled,
    staleTime: 15_000,
    refetchInterval: 30_000,
    queryOptions: { retry: false },
  });

  const transfers = useQuery({
    queryKey: ["vender-hoje-transfers", userId],
    enabled: Boolean(userId),
    refetchInterval: 30_000,
    retry: false,
    queryFn: async () => {
      const { data, error } = await supabase
        .from("crm_leads")
        .select("id,contact_name,contact_number,conversation_id,updated_at")
        .eq("assigned_seller_id", userId as string)
        .eq("lifecycle_status", "active")
        .eq("routing_source", "campaign_qualified_reply")
        .is("next_action_at", null)
        .order("updated_at", { ascending: false })
        .limit(20);
      if (error) throw new Error("transfers_unavailable");
      return (data ?? []) as SellerTransfer[];
    },
  });

  const agenda = useQuery({
    queryKey: ["vender-hoje-agenda", empresaId],
    enabled: Boolean(empresaId),
    refetchInterval: 60_000,
    retry: false,
    queryFn: () => fetchAgenda(empresaId as string),
  });

  const postsale = useQuery({
    queryKey: ["vender-hoje-postsale", empresaId],
    enabled: Boolean(empresaId),
    refetchInterval: 60_000,
    retry: false,
    queryFn: () => fetchPostsaleQueue(empresaId as string),
  });

  const actionItems = useMemo(() => actions.data?.items ?? [], [actions.data]);
  const transferList = useMemo(() => transfers.data ?? [], [transfers.data]);

  // Motivo e valor da transferência vêm do resumo do handoff (até 20 leads por chamada).
  const briefIds = useMemo(() => {
    const ids = new Set<string>(transferList.map((item) => item.id));
    const endOfToday = endOfSaoPauloDay().getTime();
    for (const item of actionItems) {
      if (item.nextActionAt && new Date(item.nextActionAt).getTime() <= endOfToday) {
        ids.add(item.leadId);
      }
    }
    return [...ids].slice(0, 20);
  }, [transferList, actionItems]);

  const briefs = useQuery({
    queryKey: ["vender-hoje-briefs", empresaId, briefIds.join(",")],
    enabled: Boolean(empresaId) && briefIds.length > 0,
    refetchInterval: 60_000,
    retry: false,
    queryFn: () => fetchHandoffBriefs(empresaId as string, briefIds),
  });

  const queues = useMemo(
    () =>
      buildTodayQueues({
        actionItems,
        transfers: transferList,
        briefs: briefs.data,
        agenda: agenda.data?.enabled ? agenda.data.items : [],
        postsale: postsale.data?.items ?? [],
      }),
    [actionItems, transferList, briefs.data, agenda.data, postsale.data],
  );

  return {
    queues,
    actionItems,
    postsaleEnabled: postsale.data?.enabled === true,
    isLoading: enabled && (actions.isLoading || transfers.isLoading),
    isError: actions.isError && transfers.isError,
    refetch: () => {
      void actions.refetch();
      void transfers.refetch();
      void agenda.refetch();
      void postsale.refetch();
    },
  };
}

export type MonthHeader = {
  goalCents: number;
  actualCents: number;
  percent: number | null;
  commissionCents: number | null;
  isLoading: boolean;
  /** A leitura do mês falhou: não é o mesmo que meta indefinida. */
  isError?: boolean;
};

/** Meta e comissão do mês, com a mesma regra do Meu Dia (meta padrão da franquia sem meta própria). */
export function useMonthHeader(empresaId: string | null | undefined): MonthHeader {
  const franquiaTelas = useFranquiaTelasUnificadas();
  const workspace = useEvaV11ReadModel<EvaSellerWorkspaceSummary>({
    name: "eva_seller_workspace_summary",
    args: { p_empresa_id: empresaId },
    enabled: Boolean(empresaId),
    refetchInterval: 30_000,
    queryOptions: { retry: false },
  });
  const ranking = useQuery({
    queryKey: ["seller-home-ranking", empresaId],
    enabled: Boolean(empresaId),
    staleTime: 60_000,
    retry: false,
    queryFn: () => fetchTeamRanking(empresaId as string),
  });

  const data = workspace.data;
  const myRow = ranking.data?.enabled ? ranking.data.items.find((item) => item.isMe) : undefined;
  const fallbackGoal =
    myRow || franquiaTelas.vendedor
      ? metaDoVendedorCents(
          myRow?.goalSource === "vendedor" ? myRow.goalCents : null,
          ranking.data?.defaultGoalCents,
        )
      : 0;
  const ownGoal = data?.quota.targetCents ?? 0;
  const goalCents = ownGoal > 0 ? ownGoal : fallbackGoal;
  const actualCents = ownGoal > 0 ? (data?.quota.actualCents ?? 0) : (myRow?.receivedCents ?? 0);
  const percent =
    goalCents <= 0
      ? null
      : ownGoal > 0
        ? (data?.quota.attainmentPercent ?? null)
        : percentualDaMeta(actualCents, goalCents);
  const commissionCents = data?.earnings.estimatedCents ?? data?.earnings.entitlementCents ?? null;

  return {
    goalCents,
    actualCents,
    percent,
    commissionCents,
    isLoading: workspace.isLoading,
    isError: workspace.isError,
  };
}
