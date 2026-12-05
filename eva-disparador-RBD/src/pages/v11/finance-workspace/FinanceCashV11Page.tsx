import { useMemo } from "react";
import {
  ArrowDownRight,
  ArrowUpRight,
  CalendarDays,
  CircleAlert,
  Landmark,
  RefreshCw,
  TrendingUp,
  WalletCards,
} from "lucide-react";
import { Bar, BarChart, CartesianGrid, XAxis, YAxis } from "recharts";
import { useSearchParams } from "react-router-dom";
import { Button } from "@/components/ui/button";
import {
  ChartContainer,
  ChartTooltip,
  ChartTooltipContent,
  type ChartConfig,
} from "@/components/ui/chart";
import { ResponsiveTable, type ResponsiveColumn } from "@/components/eva/ds";
import { EmptyState, GlassCard, MetricCard, PageHeader, StatusBadge } from "@/components/eva";
import { V11ReadModelError } from "@/components/eva/V11ReadModelState";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { formatMoneyCents } from "@/lib/eva/v11/format";

type CashProjection = {
  days?: number;
  expectedInflowCents?: number;
  expectedPayablesCents?: number;
  expectedDebtServiceCents?: number;
  netForecastCents?: number;
};

const HORIZONS = [7, 30, 60] as const;

const chartConfig = {
  entradas: { label: "Entradas", color: "hsl(177 67% 51%)" },
  pagar: { label: "Contas a pagar", color: "hsl(24 92% 56%)" },
  divida: { label: "Serviço da dívida", color: "hsl(278 72% 66%)" },
  projetado: { label: "Saldo projetado", color: "hsl(170 72% 46%)" },
} satisfies ChartConfig;

function readHorizon(value: string | null) {
  const parsed = Number(value);
  return HORIZONS.includes(parsed as (typeof HORIZONS)[number]) ? parsed : 30;
}

function dateRange(days: number) {
  const start = new Date();
  const end = new Date(start);
  end.setDate(start.getDate() + days);
  const formatter = new Intl.DateTimeFormat("pt-BR", { day: "2-digit", month: "short" });
  return `${formatter.format(start)} — ${formatter.format(end)}`;
}

function isEmpty(data: CashProjection) {
  return [
    data.expectedInflowCents,
    data.expectedPayablesCents,
    data.expectedDebtServiceCents,
    projectionNet(data),
  ].every((value) => !value);
}

function projectionNet(data: CashProjection) {
  return data.netForecastCents ?? 0;
}

function centsAxis(value: number) {
  return new Intl.NumberFormat("pt-BR", {
    notation: "compact",
    maximumFractionDigits: 1,
    style: "currency",
    currency: "BRL",
  }).format(value / 100);
}

export default function FinanceCashV11Page() {
  const runtime = useEvaV11Runtime();
  const context = runtime.data;
  const [searchParams, setSearchParams] = useSearchParams();
  const days = readHorizon(searchParams.get("dias"));
  const usePrimaryUnit = searchParams.get("unidade") === "principal";
  const businessUnitId = usePrimaryUnit ? (context?.primaryBusinessUnitId ?? null) : null;

  const cash = useEvaV11ReadModel<CashProjection>({
    name: "eva_cash_forecast",
    args: context
      ? {
          p_empresa_id: context.empresaId,
          p_days: days,
          p_business_unit_id: businessUnitId,
        }
      : {},
    enabled: Boolean(context),
    refetchInterval: 30_000,
  });

  const data = cash.data;
  const totalCommitments =
    (data?.expectedPayablesCents ?? 0) + (data?.expectedDebtServiceCents ?? 0);
  const chartData = useMemo(
    () => [
      { etapa: "Entradas", entradas: data?.expectedInflowCents ?? 0 },
      { etapa: "A pagar", pagar: data?.expectedPayablesCents ?? 0 },
      { etapa: "Dívida", divida: data?.expectedDebtServiceCents ?? 0 },
      { etapa: "Projetado", projetado: data ? projectionNet(data) : 0 },
    ],
    [data],
  );

  const updateFilter = (key: "dias" | "unidade", value: string | null) => {
    const next = new URLSearchParams(searchParams);
    if (value) next.set(key, value);
    else next.delete(key);
    setSearchParams(next, { replace: true });
  };

  const refreshCash = () => void cash.refetch();

  if (runtime.isLoading || cash.isLoading) return <CashFlowLoading />;
  if (cash.isError) {
    return (
      <V11ReadModelError
        message={cash.error instanceof Error ? cash.error.message : undefined}
        onRetry={refreshCash}
      />
    );
  }
  if (!data) return null;

  const projectionIsEmpty = isEmpty(data);
  const alert = buildAlert(data, totalCommitments);

  return (
    <div className="space-y-5 pb-8 sm:space-y-6">
      <PageHeader
        eyebrow="Financeiro EVA"
        title="Centro de comando financeiro"
        description="Decida com confiança o caixa previsto para os próximos dias."
        actions={
          <Button
            variant="outline"
            size="icon"
            className="size-10"
            onClick={refreshCash}
            disabled={cash.isFetching}
            aria-label="Atualizar projeção de caixa"
            title="Atualizar projeção de caixa"
          >
            <RefreshCw className={cash.isFetching ? "size-4 animate-spin" : "size-4"} />
          </Button>
        }
      />

      <section
        aria-label="Filtros da projeção de caixa"
        className="flex flex-col gap-3 rounded-2xl border border-border/70 bg-card/40 p-3 sm:flex-row sm:items-center sm:justify-between"
      >
        <div className="flex items-center gap-2 text-sm font-medium text-muted-foreground">
          <CalendarDays className="size-4 text-primary" aria-hidden="true" />
          <span>{dateRange(days)}</span>
        </div>
        <div className="flex flex-wrap gap-2" role="group" aria-label="Período e unidade">
          {HORIZONS.map((option) => (
            <Button
              key={option}
              size="sm"
              variant={days === option ? "default" : "outline"}
              onClick={() => updateFilter("dias", String(option))}
            >
              {option} dias
            </Button>
          ))}
          {context?.primaryBusinessUnitId ? (
            <Button
              size="sm"
              variant={usePrimaryUnit ? "default" : "outline"}
              onClick={() => updateFilter("unidade", usePrimaryUnit ? null : "principal")}
            >
              {usePrimaryUnit ? "Minha unidade" : "Todas as unidades"}
            </Button>
          ) : null}
        </div>
      </section>

      <section className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4" aria-label="Resumo da projeção">
        <MetricCard
          label="Saldo projetado"
          value={formatMoneyCents(projectionNet(data))}
          helper={`Ao final de ${days} dias`}
          icon={WalletCards}
          tone={projectionNet(data) < 0 ? "danger" : "success"}
        />
        <MetricCard
          label="Entradas previstas"
          value={formatMoneyCents(data.expectedInflowCents)}
          helper="Parcelas em aberto que vencem no período"
          icon={ArrowUpRight}
          tone="success"
        />
        <MetricCard
          label="Contas a pagar"
          value={formatMoneyCents(data.expectedPayablesCents)}
          helper="Compromissos pendentes no horizonte"
          icon={ArrowDownRight}
          tone="warning"
        />
        <MetricCard
          label="Serviço da dívida"
          value={formatMoneyCents(data.expectedDebtServiceCents)}
          helper="Principal, juros e taxas pendentes"
          icon={Landmark}
          tone={(data.expectedDebtServiceCents ?? 0) > 0 ? "warning" : "neutral"}
        />
      </section>

      {projectionIsEmpty ? (
        <EmptyState
          title="Ainda não há movimentos no horizonte selecionado"
          description="A EVA confirmou R$ 0,00 para entradas, contas a pagar e serviço da dívida neste recorte. Quando os lançamentos estiverem disponíveis, esta central mostrará a composição da projeção."
          action={
            <Button variant="outline" onClick={refreshCash} disabled={cash.isFetching}>
              <RefreshCw className="size-4" />
              Atualizar projeção
            </Button>
          }
        />
      ) : (
        <section
          className="grid gap-5 xl:grid-cols-[minmax(0,1fr)_22rem]"
          aria-label="Análise da projeção"
        >
          <GlassCard className="overflow-hidden p-4 sm:p-5">
            <div className="flex flex-col gap-2 border-b border-border/70 pb-4 sm:flex-row sm:items-start sm:justify-between">
              <div>
                <h2 className="text-base font-semibold">Composição da projeção</h2>
                <p className="mt-1 text-sm text-muted-foreground">
                  Entradas e compromissos consolidados no mesmo recorte financeiro.
                </p>
              </div>
              <StatusBadge tone="info">Atualização automática</StatusBadge>
            </div>
            <ChartContainer config={chartConfig} className="mt-5 h-[18rem] w-full sm:h-[21rem]">
              <BarChart data={chartData} margin={{ top: 10, right: 8, left: -12, bottom: 0 }}>
                <CartesianGrid vertical={false} strokeDasharray="3 3" />
                <XAxis dataKey="etapa" tickLine={false} axisLine={false} />
                <YAxis tickLine={false} axisLine={false} tickFormatter={centsAxis} width={62} />
                <ChartTooltip
                  cursor={{ fill: "hsl(var(--muted) / 0.35)" }}
                  content={
                    <ChartTooltipContent
                      hideLabel
                      formatter={(value, name) => {
                        const key = String(name) as keyof typeof chartConfig;
                        return (
                          <div className="flex w-full justify-between gap-5">
                            <span className="text-muted-foreground">
                              {chartConfig[key]?.label ?? name}
                            </span>
                            <span className="font-medium text-foreground">
                              {formatMoneyCents(Number(value))}
                            </span>
                          </div>
                        );
                      }}
                    />
                  }
                />
                <Bar dataKey="entradas" fill="var(--color-entradas)" radius={[6, 6, 0, 0]} />
                <Bar dataKey="pagar" fill="var(--color-pagar)" radius={[6, 6, 0, 0]} />
                <Bar dataKey="divida" fill="var(--color-divida)" radius={[6, 6, 0, 0]} />
                <Bar dataKey="projetado" fill="var(--color-projetado)" radius={[6, 6, 0, 0]} />
              </BarChart>
            </ChartContainer>

            <div className="mt-3 min-w-0">
              <ResponsiveTable
                caption="Composição financeira da projeção de caixa"
                columns={FLOW_COLUMNS}
                rows={flowRows(data, days)}
                getRowKey={(row) => row.label}
              />
            </div>
          </GlassCard>

          <aside className="space-y-3" aria-label="Alertas e recomendações">
            <h2 className="px-1 text-base font-semibold">Alertas e recomendações</h2>
            <AlertCard alert={alert} />
            <GlassCard className="p-5">
              <div className="flex items-start gap-3">
                <span className="grid size-9 shrink-0 place-items-center rounded-xl bg-primary/10 text-primary">
                  <TrendingUp className="size-4" aria-hidden="true" />
                </span>
                <div>
                  <h3 className="font-medium">Leitura responsável</h3>
                  <p className="mt-1 text-sm leading-6 text-muted-foreground">
                    Esta visão consolida a previsão disponível. A data exata de cada movimento deve
                    ser conferida nas áreas de receber, pagar e dívidas.
                  </p>
                </div>
              </div>
            </GlassCard>
          </aside>
        </section>
      )}

      <p className="text-center text-xs text-muted-foreground">
        Os valores apresentados são projeções e podem sofrer alteração conforme novos lançamentos
        forem registrados.
      </p>
    </div>
  );
}

type FlowItem = {
  label: string;
  detail: string;
  value: number;
  positive: boolean;
  total?: boolean;
};

function flowRows(data: CashProjection, days: number): FlowItem[] {
  const net = projectionNet(data);
  return [
    {
      label: "Entradas previstas",
      detail: "Parcelas em aberto no período",
      value: data.expectedInflowCents ?? 0,
      positive: true,
    },
    {
      label: "Contas a pagar",
      detail: "Compromissos pendentes",
      value: data.expectedPayablesCents ?? 0,
      positive: false,
    },
    {
      label: "Serviço da dívida",
      detail: "Principal, juros e taxas",
      value: data.expectedDebtServiceCents ?? 0,
      positive: false,
    },
    {
      label: "Saldo projetado",
      detail: `Resultado em ${days} dias`,
      value: net,
      positive: net >= 0,
      total: true,
    },
  ];
}

const FLOW_COLUMNS: ResponsiveColumn<FlowItem>[] = [
  {
    key: "componente",
    header: "Componente",
    primary: true,
    cell: (row) => (
      <>
        <span
          className={row.total ? "block font-semibold text-foreground" : "block text-foreground"}
        >
          {row.label}
        </span>
        <span className="text-xs font-normal text-muted-foreground">{row.detail}</span>
      </>
    ),
  },
  {
    key: "impacto",
    header: "Impacto",
    cell: (row) => (
      <span className={row.positive ? "text-success" : "text-muted-foreground"}>
        {row.positive ? "+ Impacta positivamente" : "− Compromete o caixa"}
      </span>
    ),
  },
  {
    key: "valor",
    header: "Valor",
    className: "text-right",
    cell: (row) => (
      <span className={row.positive ? "font-semibold text-success" : "text-foreground"}>
        {row.positive ? "+" : "−"}
        {formatMoneyCents(Math.abs(row.value))}
      </span>
    ),
  },
];

function buildAlert(data: CashProjection, totalCommitments: number) {
  const projected = projectionNet(data);
  const inflow = data.expectedInflowCents ?? 0;
  if (projected < 0) {
    return {
      tone: "danger" as const,
      title: "Projeção negativa identificada",
      description: `O caixa projetado fecha em ${formatMoneyCents(projected)} no horizonte selecionado. Priorize a revisão de recebíveis e compromissos antes do fechamento.`,
    };
  }
  if (inflow === 0 && totalCommitments > 0) {
    return {
      tone: "warning" as const,
      title: "Compromissos sem entradas previstas",
      description: `${formatMoneyCents(totalCommitments)} em saídas previstas não possui recebíveis disponíveis neste recorte.`,
    };
  }
  if ((data.expectedDebtServiceCents ?? 0) > 0) {
    return {
      tone: "warning" as const,
      title: "Serviço da dívida no horizonte",
      description: `${formatMoneyCents(data.expectedDebtServiceCents)} está comprometido com principal, juros ou taxas pendentes.`,
    };
  }
  return {
    tone: "success" as const,
    title: "Projeção sem alerta crítico",
    description:
      "As entradas previstas cobrem os compromissos reconhecidos no horizonte atual. Continue acompanhando novos lançamentos.",
  };
}

function AlertCard({
  alert,
}: {
  alert: { tone: "danger" | "warning" | "success"; title: string; description: string };
}) {
  const iconClass =
    alert.tone === "danger"
      ? "border-destructive/40 bg-destructive/10 text-destructive"
      : alert.tone === "warning"
        ? "border-warning/35 bg-warning/10 text-warning dark:text-warning"
        : "border-success/35 bg-success/10 text-success dark:text-success";
  return (
    <GlassCard className={`border p-5 ${iconClass}`}>
      <div className="flex items-start gap-3">
        <CircleAlert className="mt-0.5 size-5 shrink-0" aria-hidden="true" />
        <div>
          <h3 className="font-medium text-foreground">{alert.title}</h3>
          <p className="mt-2 text-sm leading-6 text-muted-foreground">{alert.description}</p>
        </div>
      </div>
    </GlassCard>
  );
}

function CashFlowLoading() {
  return (
    <div
      className="space-y-5"
      role="status"
      aria-busy="true"
      aria-label="Carregando projeção de caixa"
    >
      <div className="h-20 max-w-2xl animate-pulse rounded-2xl bg-muted" />
      <div className="h-14 animate-pulse rounded-2xl bg-muted" />
      <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
        {Array.from({ length: 4 }).map((_, index) => (
          <GlassCard key={index} className="p-5">
            <div className="h-4 w-28 animate-pulse rounded bg-muted" />
            <div className="mt-5 h-9 w-36 animate-pulse rounded bg-muted" />
            <div className="mt-3 h-3 w-44 animate-pulse rounded bg-muted" />
          </GlassCard>
        ))}
      </div>
      <div className="grid gap-5 xl:grid-cols-[minmax(0,1fr)_22rem]">
        <GlassCard className="h-[30rem] animate-pulse bg-muted/40" />
        <div className="space-y-3">
          <GlassCard className="h-40 animate-pulse bg-muted/40" />
          <GlassCard className="h-36 animate-pulse bg-muted/40" />
        </div>
      </div>
    </div>
  );
}
