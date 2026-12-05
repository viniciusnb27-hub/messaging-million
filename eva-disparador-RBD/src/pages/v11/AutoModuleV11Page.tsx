import { GlassCard, PageHeader, StatusBadge } from "@/components/eva";
import {
  V11ReadModelEmpty,
  V11ReadModelError,
  V11ReadModelLoading,
} from "@/components/eva/V11ReadModelState";
import { FranchiseShareBasisPendingNotice } from "@/components/eva/FranchiseShareBasisPendingNotice";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { type EvaV11ReadModelName, useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { currentMonthRange, formatMoneyCents, formatPercent } from "@/lib/eva/v11/format";
import { getEvaV11Module } from "@/lib/eva/v11/modules";

type JsonRecord = Record<string, unknown>;

type AutoConfig = {
  readModel: EvaV11ReadModelName;
  args: (empresaId: string, primaryBusinessUnitId: string | null) => JsonRecord;
  description: string;
  refreshMs?: number;
};

const month = currentMonthRange();
const monthStart = month.start;

const CONFIG: Record<string, AutoConfig> = {
  "management.home": {
    readModel: "eva_finance_command_center",
    args: (empresaId) => ({
      p_empresa_id: empresaId,
      p_period_start: month.start,
      p_period_end: month.end,
    }),
    description:
      "Resumo gerencial da operação com resultado, caixa operacional, dívida e unidades.",
    refreshMs: 30_000,
  },
  "management.team": {
    readModel: "eva_team_management_summary",
    args: (empresaId) => ({ p_empresa_id: empresaId }),
    description: "Estrutura hierárquica, posições e unidades da organização.",
  },
  "management.hr": {
    readModel: "eva_hr_summary",
    args: (empresaId) => ({ p_empresa_id: empresaId, p_period_month: monthStart }),
    description: "Headcount, salário-base e fechamento operacional de remuneração.",
  },
  "management.goals": {
    readModel: "eva_goals_summary",
    args: (empresaId) => ({ p_empresa_id: empresaId, p_period_month: monthStart }),
    description: "Metas hierárquicas e targets efetivos do período.",
  },
  "management.franchises": {
    readModel: "eva_franchise_management_summary",
    args: (empresaId) => ({ p_empresa_id: empresaId }),
    description: "Visão consolidada da estrutura, unidades e clientes.",
    refreshMs: 30_000,
  },
  "finance.management": {
    readModel: "eva_finance_command_center",
    args: (empresaId) => ({
      p_empresa_id: empresaId,
      p_period_start: month.start,
      p_period_end: month.end,
    }),
    description: "Centro financeiro com DRE, recebíveis, contas a pagar, dívida e unidades.",
    refreshMs: 20_000,
  },
  "finance.centers": {
    readModel: "eva_finance_centers_summary",
    args: (empresaId) => ({ p_empresa_id: empresaId }),
    description: "Centros de custo e de resultado ativos na estrutura gerencial.",
  },
  "finance.units": {
    readModel: "eva_business_units_summary",
    args: (empresaId) => ({ p_empresa_id: empresaId }),
    description: "Unidades econômicas próprias, franquias e modos de consolidação.",
  },
  "finance.debts": {
    readModel: "eva_debt_summary",
    args: (empresaId) => ({ p_empresa_id: empresaId, p_business_unit_id: null }),
    description: "Dívidas, principal em aberto e vencimentos por operação.",
    refreshMs: 60_000,
  },
  "finance.cash": {
    readModel: "eva_cash_forecast",
    args: (empresaId) => ({ p_empresa_id: empresaId, p_days: 30, p_business_unit_id: null }),
    description: "Previsão de caixa de 30 dias com entradas, saídas e serviço da dívida.",
    refreshMs: 30_000,
  },
  "finance.budget": {
    readModel: "eva_budget_vs_actual",
    args: (empresaId) => ({
      p_empresa_id: empresaId,
      p_period_month: monthStart,
      p_business_unit_id: null,
    }),
    description: "Orçamento versus realizado gerencial do período.",
  },
  "franchise.home": {
    readModel: "eva_unit_360",
    args: (empresaId, unitId) => ({ p_empresa_id: empresaId, p_business_unit_id: unitId }),
    description: "Visão 360 da unidade: estrutura, equipe e clientes.",
    refreshMs: 30_000,
  },
  "franchise.bi": {
    readModel: "eva_franchise_bi_summary",
    args: (empresaId, unitId) => ({
      p_empresa_id: empresaId,
      p_business_unit_id: unitId,
      p_period_start: month.start,
      p_period_end: month.end,
    }),
    description: "BI financeiro e operacional da própria unidade, com forecast e orçamento.",
    refreshMs: 20_000,
  },
  "legal.tenders": {
    readModel: "eva_tender_summary",
    args: (empresaId) => ({ p_empresa_id: empresaId }),
    description: "Pipeline de licitações, custos atribuídos e pool de comissão dentro do teto.",
    refreshMs: 30_000,
  },
};

function labelFor(key: string) {
  return key
    .replace(/([a-z0-9])([A-Z])/g, "$1 $2")
    .replace(/_/g, " ")
    .replace(/^./, (value) => value.toUpperCase());
}

function formatPrimitive(key: string, value: unknown) {
  if (value == null) return "—";
  if (typeof value === "boolean") return value ? "Sim" : "Não";
  if (typeof value === "number") {
    const normalized = key.toLowerCase();
    if (normalized.includes("cents")) return formatMoneyCents(value);
    if (normalized.includes("percent") || normalized.includes("rate")) return formatPercent(value);
    return new Intl.NumberFormat("pt-BR").format(value);
  }
  return String(value);
}

function isPendingFranchiseShareKey(key: string) {
  return /share/i.test(key) || key.toLowerCase() === "monthlyclosings";
}

function DataNode({ value, depth = 0 }: { value: unknown; depth?: number }) {
  if (Array.isArray(value)) {
    if (!value.length) return <p className="text-sm text-muted-foreground">Nenhum registro.</p>;
    return (
      <div className="grid gap-3 lg:grid-cols-2">
        {value.map((item, index) => (
          <GlassCard key={index} className="p-4">
            <DataNode value={item} depth={depth + 1} />
          </GlassCard>
        ))}
      </div>
    );
  }

  if (value && typeof value === "object") {
    const entries = Object.entries(value as JsonRecord);
    if (!entries.length) return <p className="text-sm text-muted-foreground">Sem dados.</p>;
    return (
      <div className={depth === 0 ? "grid gap-4 md:grid-cols-2 xl:grid-cols-3" : "space-y-3"}>
        {entries.map(([key, child]) => {
          if (isPendingFranchiseShareKey(key)) {
            return (
              <GlassCard key={key} className={depth === 0 ? "p-5" : "p-3"}>
                <p className="text-xs font-medium text-muted-foreground">{labelFor(key)}</p>
                <p className="mt-2 break-words text-xl font-semibold tracking-tight text-foreground">
                  Base pendente
                </p>
              </GlassCard>
            );
          }
          const complex = child != null && typeof child === "object";
          if (complex) {
            return (
              <div key={key} className={depth === 0 ? "md:col-span-2 xl:col-span-3" : "space-y-2"}>
                <p className="text-xs font-semibold uppercase tracking-[0.18em] text-muted-foreground">
                  {labelFor(key)}
                </p>
                <DataNode value={child} depth={depth + 1} />
              </div>
            );
          }
          return (
            <GlassCard key={key} className={depth === 0 ? "p-5" : "p-3"}>
              <p className="text-xs font-medium text-muted-foreground">{labelFor(key)}</p>
              <p className="mt-2 break-words text-xl font-semibold tracking-tight text-foreground">
                {formatPrimitive(key, child)}
              </p>
            </GlassCard>
          );
        })}
      </div>
    );
  }

  return <p className="font-medium text-foreground">{String(value ?? "—")}</p>;
}

export default function AutoModuleV11Page({ moduleKey }: { moduleKey: string }) {
  const module = getEvaV11Module(moduleKey);
  const runtime = useEvaV11Runtime();
  const config = CONFIG[moduleKey];
  const context = runtime.data;
  const primaryUnitId = context?.primaryBusinessUnitId ?? null;
  const needsUnit = moduleKey.startsWith("franchise.");

  const query = useEvaV11ReadModel<JsonRecord>({
    name: config?.readModel ?? "eva_team_management_summary",
    args: context && config ? config.args(context.empresaId, primaryUnitId) : {},
    enabled: Boolean(context && config && (!needsUnit || primaryUnitId)),
    refetchInterval: config?.refreshMs ?? false,
  });

  if (!module || !config) return null;
  if (runtime.isLoading || query.isLoading) return <V11ReadModelLoading />;
  if (needsUnit && !primaryUnitId) {
    return (
      <V11ReadModelEmpty description="O login ainda não possui unidade econômica principal vinculada." />
    );
  }
  if (query.error) {
    return <V11ReadModelError message={query.error.message} onRetry={() => void query.refetch()} />;
  }
  if (!query.data || !Object.keys(query.data).length) {
    return <V11ReadModelEmpty description="Ainda não há dados para mostrar aqui." />;
  }

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow={module.group}
        title={module.title}
        description={config.description}
        actions={
          <StatusBadge tone="success">
            {query.isFetching ? "Atualizando" : "Read model ativo"}
          </StatusBadge>
        }
      />
      {[
        "management.home",
        "management.franchises",
        "finance.management",
        "finance.budget",
        "franchise.home",
        "franchise.bi",
      ].includes(moduleKey) ? (
        <FranchiseShareBasisPendingNotice />
      ) : null}
      <DataNode value={query.data} />
    </div>
  );
}
