import { useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { ArrowDownRight, ArrowUpRight, Megaphone, Minus } from "lucide-react";
import { Link } from "react-router-dom";
import { Bar, BarChart, CartesianGrid, XAxis, YAxis } from "recharts";
import { GlassCard } from "@/components/eva";
import { ManualSpendForm } from "@/components/eva/RoasPanel";
import { Button } from "@/components/ui/button";
import {
  ChartContainer,
  ChartTooltip,
  ChartTooltipContent,
  type ChartConfig,
} from "@/components/ui/chart";
import { Skeleton } from "@/components/ui/skeleton";
import { Switch } from "@/components/ui/switch";
import { Tabs, TabsList, TabsTrigger } from "@/components/ui/tabs";
import {
  ADS_PERIODS,
  adsPeriodRange,
  buildFunnel,
  deltaPct,
  groupByCampaign,
  groupByChannel,
  hasAdsActivity,
  hasCampaignGranularity,
  KPI_GOOD_DIRECTION,
  kpiValue,
  previousRange,
  type AdsGroup,
  type AdsPeriodKey,
  type KpiKey,
} from "@/lib/eva/ads-panel";
import { fetchMetaAdsReport } from "@/lib/eva/meta-ads";
import { channelLabel, fetchRoasReport, type RoasReport } from "@/lib/eva/roas";
import {
  fetchSalesAutonomyReport,
  formatAutonomyRate,
  salesHandoffReasonLabel,
} from "@/lib/eva/sales-autonomy";
import { formatMoneyCents } from "@/lib/eva/v11/format";
import { cn } from "@/lib/utils";

const money = (cents: number | null) => (cents === null ? "—" : formatMoneyCents(cents));
const count = (value: number | null) => (value === null ? "—" : value.toLocaleString("pt-BR"));
const roasText = (value: number | null) => (value === null ? "—" : `${value.toFixed(2)}x`);
const br = (date: string) => date.split("-").reverse().join("/");

const KPIS: ReadonlyArray<{ key: KpiKey; label: string; format: (v: number | null) => string }> = [
  { key: "spend", label: "Investimento", format: money },
  { key: "leads", label: "Contatos", format: count },
  { key: "cpl", label: "CPL", format: money },
  { key: "sales", label: "Vendas", format: count },
  { key: "cac", label: "CAC", format: money },
  { key: "roas", label: "ROAS", format: roasText },
  { key: "revenue", label: "Receita", format: money },
];

function Delta({
  kpi,
  current,
  previous,
}: {
  kpi: KpiKey;
  current: number | null;
  previous: number | null;
}) {
  const pct = deltaPct(current, previous);
  if (pct === null) {
    return <p className="mt-1 text-xs text-muted-foreground">sem base anterior</p>;
  }
  const direction = KPI_GOOD_DIRECTION[kpi];
  const good = direction === "neutral" ? null : direction === "up" ? pct > 0 : pct < 0;
  const Icon = pct === 0 ? Minus : pct > 0 ? ArrowUpRight : ArrowDownRight;
  return (
    <p
      className={cn(
        "mt-1 flex items-center gap-0.5 text-xs font-medium tabular-nums",
        pct === 0 || good === null
          ? "text-muted-foreground"
          : good
            ? "text-success"
            : "text-destructive",
      )}
    >
      <Icon className="size-3.5" aria-hidden="true" />
      {pct > 0 ? "+" : ""}
      {pct.toLocaleString("pt-BR")}%<span className="sr-only"> em relação ao período anterior</span>
    </p>
  );
}

function KpiGrid({ current, previous }: { current: RoasReport; previous?: RoasReport }) {
  return (
    <div className="grid grid-cols-2 gap-2 sm:grid-cols-4 sm:gap-3 xl:grid-cols-7">
      {KPIS.map((kpi) => {
        const value = kpiValue(current.totals, kpi.key);
        return (
          <div
            key={kpi.key}
            data-testid={`ads-kpi-${kpi.key}`}
            className="min-w-0 rounded-2xl border border-border/70 bg-background/60 p-3 sm:p-4"
          >
            <p className="truncate text-xs font-medium text-muted-foreground">{kpi.label}</p>
            <p
              className={cn(
                "mt-1 truncate text-xl font-semibold tabular-nums tracking-tight",
                value === null && "text-muted-foreground/70",
              )}
            >
              {kpi.format(value)}
            </p>
            {previous ? (
              <Delta kpi={kpi.key} current={value} previous={kpiValue(previous.totals, kpi.key)} />
            ) : null}
          </div>
        );
      })}
    </div>
  );
}

const channelChartConfig = {
  invest: { label: "Investimento", color: "hsl(var(--primary))" },
  receita: { label: "Receita", color: "hsl(var(--muted-foreground) / 0.55)" },
} satisfies ChartConfig;

const centsAxis = (v: number) => String(Math.round(v / 100));

function ChannelChart({ groups }: { groups: AdsGroup[] }) {
  const data = groups
    .filter((g) => g.totals.spendCents > 0 || g.totals.revenueCents > 0)
    .map((g) => ({
      canal: channelLabel(g.channel),
      invest: g.totals.spendCents,
      receita: g.totals.revenueCents,
    }));
  return (
    <div data-testid="ads-chart-channel" className="min-w-0">
      <GlassCard className="p-4">
        <h3 className="text-sm font-semibold">Investimento e receita por canal (R$)</h3>
        {data.length === 0 ? (
          <p className="mt-3 text-sm text-muted-foreground">
            Sem investimento nem receita no período.
          </p>
        ) : (
          <ChartContainer config={channelChartConfig} className="mt-3 h-56 w-full">
            <BarChart data={data} margin={{ top: 8, right: 8, left: -8, bottom: 0 }}>
              <CartesianGrid vertical={false} strokeDasharray="3 3" />
              <XAxis dataKey="canal" tickLine={false} axisLine={false} interval={0} fontSize={11} />
              <YAxis tickLine={false} axisLine={false} tickFormatter={centsAxis} width={44} />
              <ChartTooltip
                cursor={{ fill: "hsl(var(--muted) / 0.35)" }}
                content={
                  <ChartTooltipContent
                    formatter={(value, name) => (
                      <div className="flex w-full justify-between gap-4">
                        <span className="text-muted-foreground">
                          {channelChartConfig[name as keyof typeof channelChartConfig]?.label ??
                            name}
                        </span>
                        <span className="font-medium">{formatMoneyCents(Number(value))}</span>
                      </div>
                    )}
                  />
                }
              />
              <Bar dataKey="invest" fill="var(--color-invest)" radius={[4, 4, 0, 0]} />
              <Bar dataKey="receita" fill="var(--color-receita)" radius={[4, 4, 0, 0]} />
            </BarChart>
          </ChartContainer>
        )}
      </GlassCard>
    </div>
  );
}

function Funnel({ report }: { report: RoasReport }) {
  const steps = buildFunnel(report.totals);
  const top = Math.max(...steps.map((s) => s.value), 1);
  return (
    <div data-testid="ads-funnel" className="min-w-0">
      <GlassCard className="p-4">
        <h3 className="text-sm font-semibold">Funil: contato até venda</h3>
        <ul className="mt-3 space-y-3">
          {steps.map((step) => (
            <li key={step.key}>
              <div className="flex items-baseline justify-between gap-2 text-sm">
                <span className="font-medium">{step.label}</span>
                <span className="tabular-nums">
                  {count(step.value)}
                  {step.rateFromPrevious !== null ? (
                    <span className="ml-2 text-xs text-muted-foreground">
                      {step.rateFromPrevious.toLocaleString("pt-BR")}% da etapa anterior
                    </span>
                  ) : null}
                </span>
              </div>
              <div className="mt-1 h-2.5 overflow-hidden rounded-full bg-muted">
                <div
                  className="h-full rounded-full bg-primary"
                  style={{
                    width: `${Math.max((step.value / top) * 100, step.value > 0 ? 2 : 0)}%`,
                  }}
                />
              </div>
            </li>
          ))}
        </ul>
        <p className="mt-3 text-xs text-muted-foreground">
          Cliques e impressões ainda não chegam do Meta e do Google; o funil começa no contato.
        </p>
      </GlassCard>
    </div>
  );
}

function GroupTable({
  groups,
  mode,
  previous,
}: {
  groups: AdsGroup[];
  mode: "channel" | "campaign";
  previous?: AdsGroup[];
}) {
  const prevBy = new Map((previous ?? []).map((g) => [g.key, g]));
  return (
    <div className="overflow-x-auto">
      <table className="w-full min-w-[40rem] text-left text-sm" data-testid={`ads-table-${mode}`}>
        <caption className="sr-only">
          {mode === "channel" ? "Desempenho por canal" : "Desempenho por campanha"}
        </caption>
        <thead className="border-b border-border/70 text-xs text-muted-foreground">
          <tr>
            <th className="px-2 py-2 font-medium">{mode === "channel" ? "Canal" : "Campanha"}</th>
            <th className="px-2 py-2 text-right font-medium">Investimento</th>
            <th className="px-2 py-2 text-right font-medium">Contatos</th>
            <th className="px-2 py-2 text-right font-medium">CPL</th>
            <th className="px-2 py-2 text-right font-medium">Vendas</th>
            <th className="px-2 py-2 text-right font-medium">CAC</th>
            <th className="px-2 py-2 text-right font-medium">ROAS</th>
            <th className="px-2 py-2 text-right font-medium">Receita</th>
          </tr>
        </thead>
        <tbody>
          {groups.map((g) => {
            const prev = prevBy.get(g.key);
            const roasDelta = prev ? deltaPct(g.totals.roas, prev.totals.roas) : null;
            return (
              <tr key={g.key} className="border-b border-border/40 last:border-0">
                <td className="max-w-[14rem] px-2 py-2.5">
                  <p className="truncate font-medium">
                    {mode === "channel"
                      ? channelLabel(g.channel)
                      : g.campaignName || g.campaignKey || "Sem campanha"}
                  </p>
                  {mode === "campaign" ? (
                    <p className="truncate text-xs text-muted-foreground">
                      {channelLabel(g.channel)}
                    </p>
                  ) : null}
                </td>
                <td className="px-2 py-2.5 text-right tabular-nums">
                  {money(g.totals.spendCents)}
                </td>
                <td className="px-2 py-2.5 text-right tabular-nums">{count(g.totals.leads)}</td>
                <td className="px-2 py-2.5 text-right tabular-nums">{money(g.totals.cplCents)}</td>
                <td className="px-2 py-2.5 text-right tabular-nums">{count(g.totals.sales)}</td>
                <td className="px-2 py-2.5 text-right tabular-nums">{money(g.totals.cacCents)}</td>
                <td className="px-2 py-2.5 text-right tabular-nums">
                  {roasText(g.totals.roas)}
                  {roasDelta !== null && roasDelta !== 0 ? (
                    <span
                      className={cn(
                        "ml-1 text-xs",
                        roasDelta > 0 ? "text-success" : "text-destructive",
                      )}
                    >
                      {roasDelta > 0 ? "▲" : "▼"}
                    </span>
                  ) : null}
                </td>
                <td className="px-2 py-2.5 text-right tabular-nums">
                  {money(g.totals.revenueCents)}
                </td>
              </tr>
            );
          })}
        </tbody>
      </table>
    </div>
  );
}

export function SalesAutonomyCard({
  empresaId,
  start,
  end,
}: {
  empresaId: string | null | undefined;
  start: string;
  end: string;
}) {
  const query = useQuery({
    queryKey: ["eva-sales-autonomy", empresaId, start, end],
    enabled: Boolean(empresaId),
    staleTime: 60_000,
    retry: false,
    queryFn: () => fetchSalesAutonomyReport(empresaId as string, start, end),
  });
  const report = query.data;
  return (
    <div data-testid="sales-autonomy-card" className="min-w-0">
      <GlassCard className="space-y-3 p-4">
        <h3 className="text-sm font-semibold">Vendas sozinhas × passadas</h3>
        {query.isLoading ? (
          <Skeleton className="h-24 w-full" />
        ) : query.isError ? (
          <p className="text-sm text-muted-foreground" data-testid="sales-autonomy-error">
            Não foi possível carregar as vendas da Eva agora. Tente de novo em instantes.
          </p>
        ) : !report || report.paidSales === 0 ? (
          <p className="text-sm text-muted-foreground" data-testid="sales-autonomy-empty">
            Nenhuma venda paga no período. Quando houver, aparece aqui quantas a Eva fechou sozinha.
          </p>
        ) : (
          <>
            <div className="grid grid-cols-3 gap-2 sm:gap-3">
              <div className="rounded-2xl border border-border/70 bg-background/60 p-3">
                <p className="text-xs font-medium text-muted-foreground">Sozinha</p>
                <p className="mt-1 text-xl font-semibold tabular-nums" data-testid="sales-alone">
                  {count(report.alone)}
                </p>
                <p className="text-xs text-muted-foreground">{money(report.revenueAloneCents)}</p>
              </div>
              <div className="rounded-2xl border border-border/70 bg-background/60 p-3">
                <p className="text-xs font-medium text-muted-foreground">Passada</p>
                <p className="mt-1 text-xl font-semibold tabular-nums" data-testid="sales-handed">
                  {count(report.handed)}
                </p>
                <p className="text-xs text-muted-foreground">{money(report.revenueHandedCents)}</p>
              </div>
              <div className="rounded-2xl border border-border/70 bg-background/60 p-3">
                <p className="text-xs font-medium text-muted-foreground">Autonomia</p>
                <p className="mt-1 text-xl font-semibold tabular-nums" data-testid="sales-rate">
                  {formatAutonomyRate(report.autonomyRate)}
                </p>
                <p className="text-xs text-muted-foreground">de {count(report.paidSales)} vendas</p>
              </div>
            </div>
            {report.reasons.length > 0 ? (
              <div>
                <p className="text-xs font-medium text-muted-foreground">
                  Por que a Eva passou ao vendedor
                </p>
                <ul className="mt-1 space-y-1 text-sm">
                  {report.reasons.map((r) => (
                    <li key={r.reason} className="flex justify-between gap-2">
                      <span>{salesHandoffReasonLabel(r.reason)}</span>
                      <span className="tabular-nums">{count(r.count)}</span>
                    </li>
                  ))}
                </ul>
              </div>
            ) : null}
          </>
        )}
      </GlassCard>
    </div>
  );
}

export function AdsEmptyState() {
  return (
    <div data-testid="ads-empty-state">
      <GlassCard className="flex flex-col items-center gap-3 px-6 py-12 text-center">
        <div className="flex size-12 items-center justify-center rounded-full bg-primary/10 text-primary">
          <Megaphone className="size-6" aria-hidden="true" />
        </div>
        <h2 className="text-lg font-semibold">Nenhuma conta de anúncio conectada</h2>
        <p className="max-w-md text-sm text-muted-foreground">
          Conecte o Meta Ads ou o Google Ads para ver investimento, contatos, custo por venda e
          retorno dos anúncios aqui.
        </p>
        <Button asChild>
          <Link to="/integracoes">Conectar em Integrações</Link>
        </Button>
      </GlassCard>
    </div>
  );
}

export function AdsPerformancePanel({
  empresaId,
  userId,
}: {
  empresaId: string | null | undefined;
  userId?: string | null;
}) {
  const [periodKey, setPeriodKey] = useState<AdsPeriodKey>("30d");
  const [compare, setCompare] = useState(true);
  const [view, setView] = useState<"channel" | "campaign">("channel");
  const range = adsPeriodRange(periodKey);
  const prevRange = previousRange(range);

  const current = useQuery({
    queryKey: ["eva-roas", empresaId, range.start, range.end],
    enabled: Boolean(empresaId),
    staleTime: 60_000,
    queryFn: () => fetchRoasReport(empresaId as string, range.start, range.end),
  });
  const previous = useQuery({
    queryKey: ["eva-roas", empresaId, prevRange.start, prevRange.end],
    enabled: Boolean(empresaId) && compare,
    staleTime: 60_000,
    queryFn: () => fetchRoasReport(empresaId as string, prevRange.start, prevRange.end),
  });
  const metaAccount = useQuery({
    queryKey: ["eva-meta-ads-conn", empresaId],
    enabled: Boolean(empresaId),
    staleTime: 5 * 60_000,
    retry: false,
    queryFn: async () => {
      const r = await fetchMetaAdsReport(empresaId as string, range.start, range.end);
      return r.assets.some((a) => a.kind === "ad_account");
    },
  });

  const report = current.data;
  const connected = hasAdsActivity(report, metaAccount.data === true);
  const prev = compare ? previous.data : undefined;
  const channels = report ? groupByChannel(report.rows) : [];
  const campaigns = report ? groupByCampaign(report.rows) : [];
  const granular = report ? hasCampaignGranularity(report.rows) : false;

  return (
    <div className="space-y-4" data-testid="ads-panel">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <Tabs value={periodKey} onValueChange={(v) => setPeriodKey(v as AdsPeriodKey)}>
          <TabsList aria-label="Período" className="h-auto flex-wrap">
            {ADS_PERIODS.map((p) => (
              <TabsTrigger key={p.key} value={p.key} className="min-h-9">
                {p.label}
              </TabsTrigger>
            ))}
          </TabsList>
        </Tabs>
        <label className="flex items-center gap-2 text-sm">
          <Switch
            checked={compare}
            onCheckedChange={setCompare}
            aria-label="Comparar com período anterior"
          />
          Comparar com período anterior
        </label>
      </div>

      {current.isLoading || (!report && metaAccount.isLoading) ? (
        <Skeleton className="h-40 w-full" />
      ) : current.isError ? (
        <GlassCard className="p-4 text-sm text-muted-foreground">
          Não foi possível carregar os anúncios agora. Tente de novo em instantes.
        </GlassCard>
      ) : !report || !connected ? (
        <AdsEmptyState />
      ) : (
        <>
          <p className="text-xs text-muted-foreground">
            {br(range.start)} a {br(range.end)}
            {prev ? ` · comparado com ${br(prevRange.start)} a ${br(prevRange.end)}` : ""}
          </p>
          <KpiGrid current={report} previous={prev} />
          <div className="grid grid-cols-1 gap-4 lg:grid-cols-2">
            <ChannelChart groups={channels} />
            <Funnel report={report} />
          </div>
          <GlassCard className="space-y-3 p-4">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <h3 className="text-sm font-semibold">Desempenho detalhado</h3>
              <Tabs value={view} onValueChange={(v) => setView(v as "channel" | "campaign")}>
                <TabsList aria-label="Agrupar por">
                  <TabsTrigger value="channel">Por canal</TabsTrigger>
                  <TabsTrigger value="campaign">Por campanha</TabsTrigger>
                </TabsList>
              </Tabs>
            </div>
            {view === "channel" ? (
              <GroupTable
                groups={channels}
                mode="channel"
                previous={prev ? groupByChannel(prev.rows) : undefined}
              />
            ) : granular ? (
              <GroupTable
                groups={campaigns}
                mode="campaign"
                previous={prev ? groupByCampaign(prev.rows) : undefined}
              />
            ) : (
              <p className="text-sm text-muted-foreground" data-testid="ads-no-campaign-detail">
                Os contatos ainda não chegam identificados por campanha. Quando chegarem, cada
                campanha e anúncio aparece aqui.
              </p>
            )}
          </GlassCard>
        </>
      )}

      {empresaId ? (
        <SalesAutonomyCard empresaId={empresaId} start={range.start} end={range.end} />
      ) : null}

      {empresaId && userId ? (
        <details className="rounded-2xl border border-border/60 p-3">
          <summary className="min-h-9 cursor-pointer text-sm font-medium">
            Lançar gasto manual
          </summary>
          <div className="pt-2">
            <ManualSpendForm empresaId={empresaId} userId={userId} />
          </div>
        </details>
      ) : null}
    </div>
  );
}
