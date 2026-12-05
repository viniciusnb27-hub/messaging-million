import { createRpcCaller } from "@/lib/eva/rpc";

/**
 * Seller and team tools (Trem 47 / F12): quick replies, return agenda, team ranking by goal and
 * the "who did what" history. Every read returns { enabled: false } while its flag is off, so the
 * screens simply hide the card. Scope and permissions are enforced in the database.
 */
const rpc = createRpcCaller("seller_tools_failed");

export type QuickReply = {
  id: string;
  teamId: string | null;
  title: string;
  body: string;
  active: boolean;
};
export type QuickRepliesView = {
  enabled: boolean;
  items: QuickReply[];
  canEdit: boolean;
  isOwner: boolean;
  managedTeamIds: string[];
};
export type AgendaItem = {
  id: string;
  leadId: string;
  contactName: string | null;
  dueAt: string;
  remindBeforeMinutes: number;
  note: string | null;
  status: "open" | "done" | "cancelled";
  overdue: boolean;
  reminderDue: boolean;
};
export type AgendaView = { enabled: boolean; items: AgendaItem[]; reminderDueCount: number };
export type RankingRow = {
  position: number;
  userId: string;
  name: string;
  receivedCents: number;
  goalCents: number;
  goalSource: "vendedor" | "padrao_franquia";
  attainmentPercent: number | null;
  isMe: boolean;
};
export type RankingView = {
  enabled: boolean;
  periodMonth?: string;
  defaultGoalCents?: number;
  items: RankingRow[];
};
export type ActionHistoryItem = {
  id: string;
  createdAt: string;
  source: string;
  action: string;
  actorUserId: string | null;
  actorName: string | null;
  actorKind: "eva" | "vendedor";
  leadId: string;
  contactName: string | null;
};
export type ActionHistoryView = { enabled: boolean; items: ActionHistoryItem[] };

type Raw<T> = Partial<T> & { enabled?: boolean };

export async function fetchQuickReplies(empresaId: string): Promise<QuickRepliesView> {
  const data = await rpc<Raw<QuickRepliesView>>("eva_seller_quick_reply_list", {
    p_empresa_id: empresaId,
  });
  return {
    enabled: data?.enabled === true,
    items: data?.items ?? [],
    canEdit: data?.canEdit === true,
    isOwner: data?.isOwner === true,
    managedTeamIds: data?.managedTeamIds ?? [],
  };
}

export function saveQuickReply(input: {
  empresaId: string;
  id: string | null;
  teamId: string | null;
  title: string;
  body: string;
  active: boolean;
}) {
  return rpc<{ id: string }>("eva_seller_quick_reply_save", {
    p_empresa_id: input.empresaId,
    p_id: input.id,
    p_team_id: input.teamId,
    p_title: input.title,
    p_body: input.body,
    p_active: input.active,
  });
}

export async function fetchAgenda(empresaId: string): Promise<AgendaView> {
  const data = await rpc<Raw<AgendaView>>("eva_seller_agenda_list", {
    p_empresa_id: empresaId,
    p_include_closed: false,
  });
  return {
    enabled: data?.enabled === true,
    items: data?.items ?? [],
    reminderDueCount: data?.reminderDueCount ?? 0,
  };
}

export function addAgendaItem(input: {
  empresaId: string;
  leadId: string;
  dueAt: string;
  remindBeforeMinutes: number;
  note: string;
}) {
  return rpc<{ id: string }>("eva_seller_agenda_add", {
    p_empresa_id: input.empresaId,
    p_lead_id: input.leadId,
    p_due_at: input.dueAt,
    p_remind_before_minutes: input.remindBeforeMinutes,
    p_note: input.note || null,
  });
}

export function closeAgendaItem(empresaId: string, id: string, status: "done" | "cancelled") {
  return rpc<{ id: string }>("eva_seller_agenda_close", {
    p_empresa_id: empresaId,
    p_id: id,
    p_status: status,
  });
}

export async function fetchTeamRanking(empresaId: string): Promise<RankingView> {
  const data = await rpc<Raw<RankingView>>("eva_team_ranking", { p_empresa_id: empresaId });
  return {
    enabled: data?.enabled === true,
    periodMonth: data?.periodMonth,
    defaultGoalCents: data?.defaultGoalCents,
    items: data?.items ?? [],
  };
}

export async function fetchActionHistory(empresaId: string): Promise<ActionHistoryView> {
  const data = await rpc<Raw<ActionHistoryView>>("eva_lead_action_history", {
    p_empresa_id: empresaId,
    p_limit: 50,
  });
  return { enabled: data?.enabled === true, items: data?.items ?? [] };
}

/** Franchise commission rule (F8). Returns null while the RPC is absent or its flag is off. */
export type FranchiseCommissionLine = {
  comissaoDoMesCents: number;
  comissaoPrevistaCents: number;
};
export async function fetchFranchiseCommission(
  empresaId: string,
): Promise<FranchiseCommissionLine | null> {
  try {
    const data = await rpc<{
      enabled?: boolean;
      vendedores?: FranchiseCommissionLine[];
    }>("eva_franquia_comissao_prevista", { p_empresa_id: empresaId });
    if (!data?.enabled) return null;
    const line = data.vendedores?.[0];
    if (!line) return null;
    return {
      comissaoDoMesCents: Number(line.comissaoDoMesCents ?? 0),
      comissaoPrevistaCents: Number(line.comissaoPrevistaCents ?? 0),
    };
  } catch {
    return null;
  }
}

/** Human labels for the audit "action" codes; unknown codes fall back to a neutral phrase. */
export function describeLeadAction(action: string): string {
  const map: Record<string, string> = {
    stage_changed: "mudou a etapa",
    next_action_set: "definiu a próxima ação",
    assigned: "atribuiu o lead",
    created: "criou o lead",
    note_added: "registrou uma anotação",
    value_set: "definiu o valor da oportunidade",
  };
  return map[action] ?? "registrou uma ação";
}
