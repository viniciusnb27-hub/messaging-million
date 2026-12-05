import { useQueries, useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { useEvaCrmControlTower, type EvaShadowObservation } from "@/hooks/useEvaCrmIntelligence";
import { fetchOperationalReport, type ReportSummary } from "@/hooks/useReports";
import { fetchEvaProductByCode, type EvaProduct } from "@/lib/eva/operating-core";
import { EVA_PORTFOLIO_PRODUCT_CODES } from "@/lib/eva/product-portfolio";
import { fetchDiretoriaAtencao, type DiretoriaAtencao } from "@/lib/eva/diretoria-atencao";
import { RECONCILIATION_LIST_HREF } from "@/lib/eva/finance/reconciliation-alerts";
import { fetchCockpitSnapshot, type CockpitSnapshot } from "@/lib/eva/cockpit";
import { cockpitFilterParams } from "@/lib/eva/diretoria-filters";
import { FILTER_BAR_DEFAULT } from "@/components/eva/ds";
import {
  NET_REVENUE_GOAL_METRIC,
  netRevenueGoalTarget,
  normalizeGoalsSummary,
  type EvaGoalsSummary,
} from "@/lib/eva/v11/goals";
import { summarizeDevices, type DeviceRow } from "@/lib/eva/device-summary";
import type { ChipWarmupSummary } from "@/lib/eva/unified/integrations/integration360";
import { readFinanceOperation, useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { currentMonthRange } from "@/lib/eva/v11/format";
import type { EvaManagementDre } from "@/lib/eva/v11/read-models";
import { hasEvaV11Capability, type EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";
import {
  buildTeamManagementView,
  normalizeTeamManagementSummary,
  type EvaTeamManagementSummary,
} from "@/lib/eva/v11/team-management";
import { createRpcCaller } from "@/lib/eva/rpc";

/** One per product, from the shared portfolio (see product-portfolio.ts). */
export const EXECUTIVE_PRODUCT_CODES = EVA_PORTFOLIO_PRODUCT_CODES;

type FinanceCommandCenter = {
  payablesPendingCents?: number;
  payablesOverdueCents?: number;
  receivablesAvailableCents?: number;
  receivablesOverdueCents?: number;
  debtBalanceCents?: number;
};

type ClinicOnboardingSummary = {
  authLinkedClients: number;
  verifiedProviderBindings: number;
  identityReadyClients: number;
};

/** Generated database types lag behind the V11 RPC catalog; keep the cast in one place. */
const rpc = createRpcCaller("executive_overview_rpc_failed");

type AgentRow = { id: string; status: string | null };

type Refetchable = { isFetching: boolean; refetch: () => unknown };

/** One independent block of the overview: a failure here never hides the others. */
export type OverviewBlock<T> = {
  data: T | null;
  isLoading: boolean;
  isError: boolean;
  /** False when the runtime capabilities do not include this block. */
  enabled: boolean;
};

type BlockHook<T> = OverviewBlock<T> & { queries: Refetchable[] };

export type FinanceBlockData = {
  dre: EvaManagementDre | null;
  center: FinanceCommandCenter | null;
  pendingApprovals: number;
};

export type CommercialBlockData = {
  leads: { active: number; assigned: number; due: number; total: number } | null;
  delivery: { sent: number; delivered: number; replied: number; failed: number } | null;
  handoffs: { pending: number; completed: number } | null;
  last30Days: ReportSummary | null;
};

export type ProductsBlockData = {
  products: Array<{ code: string; product: EvaProduct | null }>;
  clinic: ClinicOnboardingSummary | null;
};

export type TechnologyBlockData = {
  chips: ChipWarmupSummary;
  devices: { total: number; connected: number; failing: number };
  agents: { total: number; active: number };
};

export type PeopleBlockData = { activePeople: number; activeUnits: number };

export type ExecutiveOverview = {
  period: { start: string; end: string };
  /** Contagens de cortesia, degustação, carência e notas fiscais (as mesmas do Cockpit). */
  attention?: OverviewBlock<DiretoriaAtencao>;
  /** Vendas, funil, campanhas e aprovações: o mesmo retrato que o Cockpit sempre mostrou. */
  cockpit?: OverviewBlock<CockpitSnapshot>;
  /** Meta de receita líquida do mês (cadastrada em Metas); null quando não há meta. */
  goal?: OverviewBlock<{ targetCents: number | null }>;
  finance: OverviewBlock<FinanceBlockData>;
  commercial: OverviewBlock<CommercialBlockData>;
  products: OverviewBlock<ProductsBlockData>;
  technology: OverviewBlock<TechnologyBlockData>;
  people: OverviewBlock<PeopleBlockData>;
  isFetching: boolean;
  refetch: () => void;
};

function observationValue<T>(observation: EvaShadowObservation | undefined): T | null {
  if (!observation || observation.status !== "AVAILABLE" || !observation.value) return null;
  return observation.value as T;
}

function toNumber(value: unknown) {
  return typeof value === "number" && Number.isFinite(value) ? value : 0;
}

function can(context: EvaV11RuntimeContext | null | undefined, capability: string) {
  return Boolean(context?.empresaId) && hasEvaV11Capability(context, capability);
}

/** DRE and finance command center for the current month plus the pending approval queue. */
export function useFinanceBlock(
  context: EvaV11RuntimeContext | null | undefined,
): BlockHook<FinanceBlockData> {
  const empresaId = context?.empresaId ?? null;
  const period = currentMonthRange();
  const enabled = can(context, "finance.management.read");
  const dre = useEvaV11ReadModel<EvaManagementDre>({
    name: "eva_management_dre",
    args: {
      p_empresa_id: empresaId,
      p_period_start: period.start,
      p_period_end: period.end,
      p_business_unit_id: null,
    },
    enabled,
    refetchInterval: 60_000,
  });
  const center = useEvaV11ReadModel<FinanceCommandCenter>({
    name: "eva_finance_command_center",
    args: { p_empresa_id: empresaId, p_period_start: period.start, p_period_end: period.end },
    enabled,
    refetchInterval: 60_000,
  });
  // The approval queue is a direct table read; its RLS may deny a profile that
  // can read the DRE. It must never hold the finance cards hostage.
  const approvals = useQuery({
    queryKey: ["executive-overview", "approvals", empresaId],
    enabled,
    staleTime: 30_000,
    retry: false,
    queryFn: () =>
      readFinanceOperation({
        empresaId: empresaId!,
        section: "aprovacoes",
        periodStart: period.start,
        periodEnd: period.end,
      }),
  });
  return {
    enabled,
    isLoading: enabled && (dre.isLoading || center.isLoading),
    isError: dre.isError && center.isError,
    data: enabled
      ? {
          dre: dre.data ?? null,
          center: center.data ?? null,
          pendingApprovals: (approvals.data?.approvals ?? []).filter(
            (item) => item.status === "pending",
          ).length,
        }
      : null,
    queries: [dre, center, approvals],
  };
}

/** CRM control tower (leads, deliveries, handoffs) and the 30-day operational report. */
export function useCommercialBlock(
  context: EvaV11RuntimeContext | null | undefined,
): BlockHook<CommercialBlockData> {
  const empresaId = context?.empresaId ?? null;
  const enabled = can(context, "sales.workspace.read");
  const controlTower = useEvaCrmControlTower(enabled ? empresaId : null);
  const report = useQuery({
    queryKey: ["executive-overview", "operational-report", empresaId],
    enabled,
    staleTime: 60_000,
    retry: false,
    queryFn: () =>
      fetchOperationalReport({ channel: "whatsapp", period: "30d", statuses: [] }, empresaId),
  });
  const sources = controlTower.data?.sources ?? {};
  const leads = observationValue<Record<string, unknown>>(sources.leads);
  const delivery = observationValue<Record<string, unknown>>(sources.delivery);
  const handoffs = observationValue<Record<string, unknown>>(sources.handoffs);
  return {
    enabled,
    isLoading: enabled && (controlTower.isLoading || report.isLoading),
    isError: controlTower.isError && report.isError,
    data: enabled
      ? {
          leads: leads
            ? {
                active: toNumber(leads.active),
                assigned: toNumber(leads.assigned),
                due: toNumber(leads.due),
                total: toNumber(leads.total),
              }
            : null,
          delivery: delivery
            ? {
                sent: toNumber(delivery.sent),
                delivered: toNumber(delivery.delivered),
                replied: toNumber(delivery.replied),
                failed: toNumber(delivery.failed),
              }
            : null,
          handoffs: handoffs
            ? { pending: toNumber(handoffs.pending), completed: toNumber(handoffs.completed) }
            : null,
          last30Days: report.data?.summary ?? null,
        }
      : null,
    queries: [controlTower, report],
  };
}

/** Product registry state for the portfolio products and the clinic onboarding summary. */
export function useProductsBlock(
  context: EvaV11RuntimeContext | null | undefined,
): BlockHook<ProductsBlockData> {
  const empresaId = context?.empresaId ?? null;
  const enabled = can(context, "executive.read");
  const products = useQueries({
    queries: EXECUTIVE_PRODUCT_CODES.map((code) => ({
      queryKey: ["eva-business-product", code],
      queryFn: () => fetchEvaProductByCode(code),
      enabled,
      staleTime: 30_000,
      retry: false,
    })),
  });
  const clinic = useQuery({
    queryKey: ["eva-clinic-onboarding", empresaId],
    enabled,
    retry: false,
    staleTime: 60_000,
    queryFn: () =>
      rpc<ClinicOnboardingSummary>("eva_clinic_onboarding_summary", { p_empresa_id: empresaId }),
  });
  return {
    enabled,
    isLoading: enabled && products.some((query) => query.isLoading),
    isError: products.every((query) => query.isError),
    data: enabled
      ? {
          products: EXECUTIVE_PRODUCT_CODES.map((code, index) => ({
            code,
            product: products[index]?.data ?? null,
          })),
          clinic: clinic.data ?? null,
        }
      : null,
    queries: [...products, clinic],
  };
}

/** WhatsApp chips, devices and agents: the operational posture of the EVA system. */
export function useTechnologyBlock(
  context: EvaV11RuntimeContext | null | undefined,
): BlockHook<TechnologyBlockData> {
  const enabled = can(context, "executive.read");
  const canIntegrations = can(context, "integrations.read");
  // Chips da empresa = dispositivos atribuídos a ela, a mesma conta do Cockpit. A tabela
  // chip_warmups tem um status antigo que não acompanha a conexão e dava "6 ativos" com 1 conectado.
  const empresaId = context?.empresaId ?? null;
  const devices = useQuery({
    queryKey: ["executive-overview", "devices", empresaId],
    enabled: canIntegrations && Boolean(empresaId),
    staleTime: 60_000,
    queryFn: async () => {
      const table = supabase as unknown as {
        from(name: string): {
          select(columns: string): {
            eq(
              column: string,
              value: string,
            ): {
              is(column: string, value: null): PromiseLike<{ data: unknown; error: unknown }>;
            };
            in(column: string, values: string[]): PromiseLike<{ data: unknown; error: unknown }>;
          };
        };
      };
      const assigned = await table
        .from("device_empresa_assignments")
        .select("device_id")
        .eq("empresa_id", empresaId as string)
        .is("released_at", null);
      if (assigned.error) throw assigned.error;
      const ids = ((assigned.data ?? []) as Array<{ device_id: string }>).map(
        (row) => row.device_id,
      );
      if (!ids.length) return [] as DeviceRow[];
      const { data, error } = await table
        .from("devices")
        .select("id, status, failure_streak, circuit_open_until")
        .in("id", ids);
      if (error) throw error;
      return (data ?? []) as DeviceRow[];
    },
  });
  const atencao = useQuery({
    // Mesma chave do Cockpit: uma só leitura serve as duas telas.
    queryKey: ["eva-diretoria-atencao", empresaId],
    enabled: enabled && Boolean(empresaId),
    staleTime: 60_000,
    retry: false,
    queryFn: () => fetchDiretoriaAtencao(empresaId as string),
  });
  const agents = useQuery({
    queryKey: ["executive-overview", "agents"],
    enabled,
    staleTime: 60_000,
    queryFn: async () => {
      const { data, error } = await supabase.from("agents").select("id, status");
      if (error) throw error;
      return (data ?? []) as AgentRow[];
    },
  });
  const deviceSummary = summarizeDevices(devices.data ?? []);
  const agentRows = agents.data ?? [];
  return {
    enabled,
    isLoading: enabled && (devices.isLoading || agents.isLoading),
    isError: devices.isError && agents.isError,
    data: enabled
      ? {
          chips: {
            TOTAL: deviceSummary.total,
            ACTIVE: deviceSummary.connected,
            AVAILABLE: 0,
            WARMING: atencao.data?.chips.warming ?? 0,
            READY: 0,
            BLOCKED: deviceSummary.down,
          },
          devices: {
            total: deviceSummary.total,
            connected: deviceSummary.connected,
            failing: deviceSummary.down,
          },
          agents: {
            total: agentRows.length,
            active: agentRows.filter((agent) => agent.status === "active").length,
          },
        }
      : null,
    queries: [devices, atencao, agents],
  };
}

/** Cortesia que vence, carência, notas fiscais com erro: o mesmo número do Cockpit. */
export function useAttentionBlock(
  context: EvaV11RuntimeContext | null | undefined,
): BlockHook<DiretoriaAtencao> {
  const empresaId = context?.empresaId ?? null;
  const enabled = can(context, "executive.read");
  const atencao = useQuery({
    queryKey: ["eva-diretoria-atencao", empresaId],
    enabled,
    staleTime: 60_000,
    retry: false,
    queryFn: () => fetchDiretoriaAtencao(empresaId as string),
  });
  return {
    enabled,
    isLoading: enabled && atencao.isLoading,
    isError: atencao.isError,
    data: enabled ? (atencao.data ?? null) : null,
    queries: [atencao],
  };
}

/** Vendas, funil, campanhas e aprovações do dia: a mesma leitura (e a mesma chave) do Cockpit. */
export function useCockpitBlock(
  context: EvaV11RuntimeContext | null | undefined,
): BlockHook<CockpitSnapshot> {
  const empresaId = context?.empresaId ?? null;
  const enabled = can(context, "executive.read");
  const params = cockpitFilterParams({ ...FILTER_BAR_DEFAULT });
  const snapshot = useQuery({
    queryKey: ["eva-cockpit", empresaId, params],
    enabled,
    staleTime: 30_000,
    refetchInterval: 60_000,
    retry: false,
    queryFn: () => fetchCockpitSnapshot(empresaId as string, params),
  });
  return {
    enabled,
    isLoading: enabled && snapshot.isLoading,
    isError: snapshot.isError,
    data: enabled ? (snapshot.data ?? null) : null,
    queries: [snapshot],
  };
}

/** Indicador de meta do cartão "Receita líquida do mês": a meta da empresa, cadastrada em Metas. */
export const REVENUE_GOAL_METRIC = NET_REVENUE_GOAL_METRIC;

export function useGoalBlock(
  context: EvaV11RuntimeContext | null | undefined,
): BlockHook<{ targetCents: number | null }> {
  const empresaId = context?.empresaId ?? null;
  const enabled = can(context, "goals.read");
  const goals = useEvaV11ReadModel<EvaGoalsSummary>({
    name: "eva_goals_summary",
    args: { p_empresa_id: empresaId, p_period_month: currentMonthRange().start },
    enabled,
    staleTime: 60_000,
  });
  const target = netRevenueGoalTarget(goals.data ? normalizeGoalsSummary(goals.data) : null);
  return {
    enabled,
    isLoading: enabled && goals.isLoading,
    isError: goals.isError,
    data: enabled && goals.data ? { targetCents: target } : null,
    queries: [goals],
  };
}

/** Active people and units from the organisation chart. */
export function usePeopleBlock(
  context: EvaV11RuntimeContext | null | undefined,
): BlockHook<PeopleBlockData> {
  const empresaId = context?.empresaId ?? null;
  const enabled = can(context, "org.read");
  const team = useEvaV11ReadModel<EvaTeamManagementSummary>({
    name: "eva_team_management_summary",
    args: { p_empresa_id: empresaId },
    enabled,
    staleTime: 60_000,
  });
  const view = team.data
    ? buildTeamManagementView(normalizeTeamManagementSummary(team.data))
    : null;
  return {
    enabled,
    isLoading: enabled && team.isLoading,
    isError: team.isError,
    data: view
      ? { activePeople: view.metrics.activePeople, activeUnits: view.metrics.activeUnits }
      : null,
    queries: [team],
  };
}

function strip<T>({ queries: _queries, ...block }: BlockHook<T>): OverviewBlock<T> {
  return block;
}

/**
 * Composes read models that already exist into one executive snapshot. Every
 * block is gated by the same capabilities as the screen it links to, so the
 * overview never shows a number the person could not open.
 */
export function useExecutiveOverview(
  context: EvaV11RuntimeContext | null | undefined,
): ExecutiveOverview {
  const period = currentMonthRange();
  const finance = useFinanceBlock(context);
  const commercial = useCommercialBlock(context);
  const products = useProductsBlock(context);
  const technology = useTechnologyBlock(context);
  const people = usePeopleBlock(context);
  const attention = useAttentionBlock(context);
  const cockpit = useCockpitBlock(context);
  const goal = useGoalBlock(context);
  const queries = [
    ...attention.queries,
    ...cockpit.queries,
    ...goal.queries,
    ...finance.queries,
    ...commercial.queries,
    ...products.queries,
    ...technology.queries,
    ...people.queries,
  ];

  return {
    period,
    finance: strip(finance),
    commercial: strip(commercial),
    products: strip(products),
    technology: strip(technology),
    people: strip(people),
    attention: strip(attention),
    cockpit: strip(cockpit),
    goal: strip(goal),
    isFetching: queries.some((query) => query.isFetching),
    refetch: () => {
      for (const query of queries) void query.refetch();
    },
  };
}

export type AttentionItem = {
  id: string;
  title: string;
  detail: string;
  href: string;
  /** Texto do botão de 1 clique ("Ver chips"). */
  action: string;
  tone: "warning" | "danger";
};

function countLabel(value: number, singular: string, pluralForm: string) {
  return `${value} ${value === 1 ? singular : pluralForm}`;
}

/** Exceptions worth a decision today, each linked to the screen where it is resolved. */
export function buildAttentionItems(
  overview: Pick<
    ExecutiveOverview,
    "finance" | "commercial" | "technology" | "attention" | "cockpit"
  >,
  formatMoney: (cents: number) => string,
): AttentionItem[] {
  const items: AttentionItem[] = [];
  const finance = overview.finance.data;
  const commercial = overview.commercial.data;
  const technology = overview.technology.data;
  const attention = overview.attention?.data ?? null;
  const cockpit = overview.cockpit?.data ?? null;

  if (cockpit && cockpit.pendingApprovals.campaigns > 0) {
    items.push({
      id: "campaign-approvals",
      title: countLabel(
        cockpit.pendingApprovals.campaigns,
        "campanha aguardando aprovação",
        "campanhas aguardando aprovação",
      ),
      detail: "Nada é enviado antes da sua decisão.",
      href: "/campaigns",
      action: "Revisar",
      tone: "warning",
    });
  }
  if (finance && finance.pendingApprovals > 0) {
    items.push({
      id: "approvals",
      title: countLabel(
        finance.pendingApprovals,
        "aprovação financeira aguardando",
        "aprovações financeiras aguardando",
      ),
      detail: "Pagamentos e recebimentos só seguem depois da sua decisão.",
      href: "/financeiro/operacao/aprovacoes",
      action: "Aprovar",
      tone: "warning",
    });
  }
  if (finance?.center?.payablesOverdueCents && finance.center.payablesOverdueCents > 0) {
    items.push({
      id: "payables-overdue",
      title: `${formatMoney(finance.center.payablesOverdueCents)} em contas a pagar atrasadas`,
      detail: "Vencimentos já passados que ainda não foram liquidados.",
      href: "/financeiro/operacao/pagar",
      action: "Ver contas",
      tone: "danger",
    });
  }
  if (finance?.dre?.dataQualityStatus === "attention") {
    items.push({
      id: "dre-quality",
      title: "Resultado do mês com dados a revisar",
      detail: "Parte dos lançamentos ainda não fechou; o DRE pode mudar.",
      href: "/financeiro/dre",
      action: "Revisar",
      tone: "warning",
    });
  }
  if (attention && attention.courtesy.ending7d > 0) {
    items.push({
      id: "courtesy-ending",
      title: countLabel(
        attention.courtesy.ending7d,
        "cortesia vence em até 7 dias",
        "cortesias vencem em até 7 dias",
      ),
      detail: "Decida na ficha do cliente: estender, encerrar, cobrar ou marcar paga por fora.",
      href: "/crm/clientes",
      action: "Ver clientes",
      tone: "warning",
    });
  }
  if (attention && attention.overdue.suspended > 0) {
    items.push({
      id: "contracts-suspended",
      title: countLabel(
        attention.overdue.suspended,
        "contrato suspenso por atraso",
        "contratos suspensos por atraso",
      ),
      detail: `Passaram da carência de ${attention.overdue.graceDays} dias e perderam o acesso.`,
      href: "/crm/clientes",
      action: "Ver clientes",
      tone: "danger",
    });
  }
  if (attention && attention.nfse.error > 0) {
    items.push({
      id: "nfse-error",
      title: countLabel(attention.nfse.error, "nota fiscal com erro", "notas fiscais com erro"),
      detail: "A emissão falhou; confira o motivo e reemita em Notas fiscais.",
      href: "/financeiro/notas-fiscais",
      action: "Ver notas",
      tone: "danger",
    });
  }
  if (attention && attention.trial.identityReview > 0) {
    items.push({
      id: "trial-identity",
      title: countLabel(
        attention.trial.identityReview,
        "degustação espera revisão de identidade",
        "degustações esperam revisão de identidade",
      ),
      detail: "O acesso só abre depois que a identidade for conferida.",
      href: "/crm/clientes",
      action: "Revisar",
      tone: "warning",
    });
  }
  if (attention && attention.financeReconciliation.open > 0) {
    const { open, blocking, errors } = attention.financeReconciliation;
    items.push({
      id: "finance-reconciliation",
      title: countLabel(
        open,
        "divergência na conciliação do financeiro",
        "divergências na conciliação do financeiro",
      ),
      detail: "Pagamento, contrato ou acesso da LSX que não bate. Conferida a cada hora.",
      href: RECONCILIATION_LIST_HREF,
      action: "Ver divergências",
      tone: blocking > 0 || errors > 0 ? "danger" : "warning",
    });
  }
  if (attention && attention.dataQualityOpen > 0) {
    items.push({
      id: "data-quality",
      title: countLabel(
        attention.dataQualityOpen,
        "pendência de dados aberta",
        "pendências de dados abertas",
      ),
      detail: "Cadastro e clínica com informação a corrigir.",
      href: "/clinica",
      action: "Ver pendências",
      tone: "warning",
    });
  }
  if (commercial?.leads && commercial.leads.due > 0) {
    items.push({
      id: "leads-due",
      title: countLabel(
        commercial.leads.due,
        "lead com próximo passo vencido",
        "leads com próximo passo vencido",
      ),
      detail: "Oportunidades ativas sem ação na data combinada.",
      href: "/crm",
      action: "Ver leads",
      tone: "warning",
    });
  }
  if (commercial?.handoffs && commercial.handoffs.pending > 0) {
    items.push({
      id: "handoffs",
      title: countLabel(
        commercial.handoffs.pending,
        "conversa aguardando transferência",
        "conversas aguardando transferência",
      ),
      detail: "Atendimentos passados para humano que ainda não foram assumidos.",
      href: "/inbox",
      action: "Ver conversas",
      tone: "warning",
    });
  }
  if (commercial?.delivery && commercial.delivery.failed > 0) {
    items.push({
      id: "delivery-failed",
      title: countLabel(
        commercial.delivery.failed,
        "envio de campanha falhou",
        "envios de campanha falharam",
      ),
      detail: "Mensagens que não chegaram ao destinatário.",
      href: "/campaigns",
      action: "Ver campanhas",
      tone: "warning",
    });
  }
  if (technology && technology.chips.BLOCKED > 0) {
    items.push({
      id: "chips-blocked",
      title: countLabel(technology.chips.BLOCKED, "chip fora do ar", "chips fora do ar"),
      detail: "Números de WhatsApp desconectados, com erro ou pausados. Reconecte em Dispositivos.",
      href: "/devices",
      action: "Ver chips",
      tone: "danger",
    });
  }
  return items;
}
