import { ArrowUpRight, CheckCircle2, ChevronRight, RefreshCw } from "lucide-react";
import { Link } from "react-router-dom";
import { Button } from "@/components/ui/button";
import { Skeleton } from "@/components/ui/skeleton";
import { EmptyState, GlassCard, PageHeader, StatusBadge } from "@/components/eva";
import { PartialDataNotice } from "@/components/eva/PartialDataNotice";
import { useAuth } from "@/hooks/useAuth";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  buildAttentionItems,
  useExecutiveOverview,
  type ExecutiveOverview,
} from "@/hooks/useExecutiveOverview";
import { useEmpresaRotulo } from "@/hooks/useEmpresaRotulo";
import { ratePercent } from "@/lib/eva/cockpit";
import { formatMoneyCents, formatPercent } from "@/lib/eva/v11/format";
import { cn } from "@/lib/utils";
import { TelasJuntadas } from "@/components/eva/TelasJuntadas";

const NO_DATA = "—";

type Tone = "neutral" | "success" | "warning" | "danger";

const VALUE_TONE: Record<Tone, string> = {
  neutral: "text-foreground",
  success: "text-foreground",
  warning: "text-warning",
  danger: "text-destructive",
};

function greeting(now = new Date()) {
  const hour = now.getHours();
  if (hour < 12) return "Bom dia";
  if (hour < 18) return "Boa tarde";
  return "Boa noite";
}

function firstName(name: unknown, email: string | undefined) {
  if (typeof name === "string" && name.trim()) return name.trim().split(/\s+/)[0];
  if (email) return email.split("@")[0] ?? null;
  return null;
}

function monthLabel(isoDate: string) {
  const [year, month] = isoDate.split("-").map(Number);
  const label = new Date(year, (month ?? 1) - 1, 1).toLocaleDateString("pt-BR", {
    month: "long",
    year: "numeric",
  });
  return label.charAt(0).toUpperCase() + label.slice(1);
}

function plural(value: number, singular: string, pluralForm: string) {
  return `${value} ${value === 1 ? singular : pluralForm}`;
}

function ProgressBar({
  percent,
  tone = "primary",
}: {
  percent: number;
  tone?: "primary" | "warning";
}) {
  const width = Math.max(0, Math.min(100, percent));
  return (
    <div className="h-1.5 w-full overflow-hidden rounded-full bg-muted" aria-hidden="true">
      <div
        className={cn("h-full rounded-full", tone === "warning" ? "bg-warning" : "bg-primary")}
        style={{ width: `${width}%` }}
      />
    </div>
  );
}

function Kpi({
  href,
  label,
  value,
  helper,
  tone = "neutral",
  loading,
  badge,
  progress,
  className,
}: {
  href: string;
  label: string;
  value: string;
  helper: string;
  tone?: Tone;
  loading?: boolean;
  badge?: { label: string; tone: "success" | "warning" | "danger" | "neutral" };
  progress?: number | null;
  className?: string;
}) {
  if (loading) {
    return (
      <GlassCard className={cn("p-4", className)}>
        <Skeleton className="h-3.5 w-24" />
        <Skeleton className="mt-3 h-8 w-32" />
        <Skeleton className="mt-3 h-3 w-36" />
      </GlassCard>
    );
  }
  return (
    <Link
      to={href}
      className={cn("block min-w-0", className)}
      aria-label={`${label}: ${value}. ${helper}`}
    >
      <GlassCard className="h-full p-4 transition hover:border-primary/40">
        <div className="flex items-start justify-between gap-2">
          <p className="text-sm text-muted-foreground">{label}</p>
          {badge ? <StatusBadge tone={badge.tone}>{badge.label}</StatusBadge> : null}
        </div>
        <p
          className={cn(
            "mt-1.5 truncate text-2xl font-semibold tabular-nums leading-tight",
            VALUE_TONE[tone],
          )}
        >
          {value}
        </p>
        {progress !== undefined && progress !== null ? (
          <div className="mt-2.5">
            <ProgressBar percent={progress} tone={progress >= 100 ? "primary" : "warning"} />
          </div>
        ) : null}
        <p className="mt-2 text-xs leading-4 text-muted-foreground">{helper}</p>
      </GlassCard>
    </Link>
  );
}

function AttentionList({ overview }: { overview: ExecutiveOverview }) {
  const items = buildAttentionItems(overview, formatMoneyCents);
  const loading =
    overview.finance.isLoading ||
    overview.commercial.isLoading ||
    overview.technology.isLoading ||
    Boolean(overview.attention?.isLoading) ||
    Boolean(overview.cockpit?.isLoading);

  return (
    <GlassCard className="overflow-hidden p-0">
      <div className="flex items-center justify-between gap-3 border-b border-border/70 px-4 py-3.5 sm:px-5">
        <h2 className="text-base font-semibold">Precisa de atenção</h2>
        {!loading ? (
          <StatusBadge tone={items.length ? "warning" : "success"}>
            {items.length ? plural(items.length, "ponto", "pontos") : "Tudo em dia"}
          </StatusBadge>
        ) : null}
      </div>
      {loading && !items.length ? (
        <div className="space-y-3 p-5">
          <Skeleton className="h-5 w-3/4" />
          <Skeleton className="h-5 w-2/3" />
        </div>
      ) : items.length ? (
        <ul className="divide-y divide-border/60">
          {items.map((item) => (
            <li key={item.id}>
              <Link
                to={item.href}
                className="group flex min-h-14 items-center justify-between gap-3 px-4 py-3 transition hover:bg-primary/[0.04] sm:px-5"
              >
                <div className="flex min-w-0 items-start gap-3">
                  <span
                    className={cn(
                      "mt-1.5 size-2.5 shrink-0 rounded-full",
                      item.tone === "danger" ? "bg-destructive" : "bg-warning",
                    )}
                    aria-hidden="true"
                  />
                  <div className="min-w-0">
                    <p className="font-medium leading-5 text-foreground">{item.title}</p>
                    <p className="mt-0.5 text-sm leading-5 text-muted-foreground">{item.detail}</p>
                  </div>
                </div>
                <span className="inline-flex shrink-0 items-center gap-0.5 text-sm font-medium text-primary">
                  {item.action}
                  <ChevronRight
                    className="size-4 transition group-hover:translate-x-0.5"
                    aria-hidden="true"
                  />
                </span>
              </Link>
            </li>
          ))}
        </ul>
      ) : (
        <div className="p-6">
          <EmptyState
            icon={CheckCircle2}
            title="Nada pendente agora"
            description="Nenhuma aprovação, atraso, conversa parada ou chip fora do ar nos dados de hoje."
          />
        </div>
      )}
    </GlassCard>
  );
}

function SectionCard({
  title,
  href,
  linkLabel,
  children,
}: {
  title: string;
  href: string;
  linkLabel: string;
  children: React.ReactNode;
}) {
  return (
    <GlassCard className="flex h-full min-w-0 flex-col p-4 sm:p-5">
      <div className="flex items-center justify-between gap-3">
        <h2 className="text-base font-semibold">{title}</h2>
        <Link
          to={href}
          className="inline-flex shrink-0 items-center gap-1 text-sm font-medium text-primary hover:underline"
        >
          {linkLabel}
          <ArrowUpRight className="size-3.5" aria-hidden="true" />
        </Link>
      </div>
      <div className="mt-4 min-w-0 flex-1">{children}</div>
    </GlassCard>
  );
}

function FunnelSummary({ overview }: { overview: ExecutiveOverview }) {
  const cockpit = overview.cockpit;
  const funnel = cockpit?.data?.funnel;
  const steps = funnel
    ? [
        { label: "Mensagens enviadas", value: funnel.sent },
        { label: "Respostas", value: funnel.replied },
        { label: "Cadastros", value: funnel.signups },
        { label: "PIX gerados", value: funnel.pixGenerated },
        { label: "PIX pagos", value: funnel.pixPaid },
      ]
    : [];
  const top = Math.max(1, ...steps.map((step) => step.value));
  const title = funnel
    ? `Funil dos últimos ${funnel.days} ${funnel.days === 1 ? "dia" : "dias"}`
    : "Funil";

  return (
    <SectionCard title={title} href="/crm" linkLabel="Abrir CRM">
      {cockpit?.isLoading ? (
        <div className="space-y-4">
          <Skeleton className="h-4 w-full" />
          <Skeleton className="h-4 w-4/5" />
          <Skeleton className="h-4 w-3/5" />
        </div>
      ) : funnel ? (
        <ul className="space-y-3.5">
          {steps.map((step) => (
            <li key={step.label}>
              <div className="flex items-baseline justify-between gap-3 text-sm">
                <span className="text-muted-foreground">{step.label}</span>
                <span className="font-semibold tabular-nums">{step.value}</span>
              </div>
              <div className="mt-1.5">
                <ProgressBar percent={(step.value / top) * 100} />
              </div>
            </li>
          ))}
        </ul>
      ) : (
        <p className="text-sm text-muted-foreground">Sem dados do funil agora.</p>
      )}
    </SectionCard>
  );
}

function RunningCampaigns({ overview }: { overview: ExecutiveOverview }) {
  const cockpit = overview.cockpit;
  const running = (cockpit?.data?.campaigns ?? []).filter(
    (campaign) => campaign.status === "running",
  );

  return (
    <SectionCard title="Campanhas rodando" href="/campaigns" linkLabel="Ver campanhas">
      {cockpit?.isLoading ? (
        <div className="space-y-4">
          <Skeleton className="h-4 w-full" />
          <Skeleton className="h-4 w-4/5" />
        </div>
      ) : !cockpit?.data ? (
        <p className="text-sm text-muted-foreground">Sem dados de campanhas agora.</p>
      ) : running.length === 0 ? (
        <p className="text-sm text-muted-foreground">Nenhuma campanha rodando agora.</p>
      ) : (
        <ul className="space-y-4">
          {running.slice(0, 4).map((campaign) => {
            const done = ratePercent(campaign.sent_count, campaign.total_contacts) ?? 0;
            const replyRate = ratePercent(campaign.replied_count, campaign.sent_count);
            return (
              <li key={campaign.id}>
                <p className="truncate text-sm font-medium">{campaign.name}</p>
                <div className="mt-1.5">
                  <ProgressBar percent={done} />
                </div>
                <p className="mt-1.5 text-xs text-muted-foreground">
                  {campaign.sent_count} de {campaign.total_contacts} enviados ·{" "}
                  {replyRate === null
                    ? "sem respostas ainda"
                    : `${formatPercent(replyRate)} respostas`}
                </p>
              </li>
            );
          })}
          {running.length > 4 ? (
            <li className="text-xs text-muted-foreground">+{running.length - 4} em execução</li>
          ) : null}
        </ul>
      )}
    </SectionCard>
  );
}

export default function ExecutiveOverviewV11Page() {
  const runtime = useEvaV11Runtime();
  const { user } = useAuth();
  const empresaName = useEmpresaRotulo();
  const overview = useExecutiveOverview(runtime.data);
  const name = firstName(user?.user_metadata?.full_name, user?.email);

  const finance = overview.finance.data;
  const commercial = overview.commercial.data;
  const technology = overview.technology.data;
  const cockpit = overview.cockpit?.data ?? null;
  const goalTarget = overview.goal?.data?.targetCents ?? null;

  const partial =
    overview.finance.isError ||
    overview.commercial.isError ||
    overview.technology.isError ||
    Boolean(overview.cockpit?.isError);

  // Receita do mês × meta: a receita é a do DRE (Financeiro); a meta é a de receita líquida da tela Metas.
  const revenueCents = finance?.dre ? finance.dre.netRevenueCents : null;
  const goalPercent =
    revenueCents !== null && goalTarget ? ratePercent(revenueCents, goalTarget) : null;

  const runningCampaigns = cockpit
    ? cockpit.campaigns.filter((campaign) => campaign.status === "running").length
    : null;
  const awaitingApproval = cockpit?.pendingApprovals.campaigns ?? 0;

  const chipsDown = technology?.chips.BLOCKED ?? 0;
  const chipsBadge = !technology
    ? undefined
    : technology.devices.total === 0
      ? { label: "Sem chips", tone: "neutral" as const }
      : chipsDown > 0
        ? { label: `${chipsDown} fora do ar`, tone: "danger" as const }
        : { label: "Tudo no ar", tone: "success" as const };

  const overdueCents = cockpit?.delinquency.overdueCents ?? 0;

  return (
    <div className="mx-auto w-full max-w-6xl space-y-5 pb-10">
      <PartialDataNotice failed={partial} onRetry={() => overview.refetch()} />
      <PageHeader
        title={name ? `${greeting()}, ${name}` : "Visão geral"}
        description={`${empresaName ?? "Sua empresa"} · ${monthLabel(overview.period.start)}`}
        actions={
          <Button
            type="button"
            variant="outline"
            size="sm"
            onClick={overview.refetch}
            disabled={overview.isFetching}
          >
            <RefreshCw
              className={cn("mr-2 size-4", overview.isFetching && "animate-spin")}
              aria-hidden="true"
            />
            Atualizar
          </Button>
        }
      />
      <TelasJuntadas parentHref="/dashboard" />

      <section
        aria-label="Indicadores"
        className="grid grid-cols-[repeat(2,minmax(0,1fr))] gap-3 lg:grid-cols-3 lg:gap-4"
      >
        <Kpi
          className="col-span-2 lg:col-span-1"
          href="/financeiro/dre"
          label="Receita líquida do mês"
          value={revenueCents !== null ? formatMoneyCents(revenueCents) : NO_DATA}
          helper={
            goalPercent !== null && goalTarget
              ? `${formatPercent(goalPercent, 0)} da meta de ${formatMoneyCents(goalTarget)}`
              : revenueCents !== null
                ? "Sem meta de receita líquida neste mês"
                : "Sem dados neste período"
          }
          progress={goalPercent}
          loading={overview.finance.isLoading}
        />
        <Kpi
          href="/reports"
          label="Vendas de hoje"
          value={cockpit ? formatMoneyCents(cockpit.sales.todayCents) : NO_DATA}
          helper={
            cockpit
              ? `${plural(cockpit.salesCount.today, "venda", "vendas")} · mês ${formatMoneyCents(cockpit.sales.monthCents)}`
              : "Sem dados de vendas"
          }
          loading={Boolean(overview.cockpit?.isLoading)}
        />
        <Kpi
          href="/financeiro/operacao/receber"
          label="A receber"
          value={
            finance?.center ? formatMoneyCents(finance.center.receivablesAvailableCents) : NO_DATA
          }
          helper={
            cockpit && overdueCents > 0
              ? `${formatMoneyCents(overdueCents)} em atraso`
              : finance?.center
                ? "Nada em atraso"
                : "Sem dados neste período"
          }
          tone={overdueCents > 0 ? "warning" : "neutral"}
          loading={overview.finance.isLoading}
        />
        <Kpi
          href="/crm"
          label="Leads em movimento"
          value={commercial?.leads ? String(commercial.leads.active) : NO_DATA}
          helper={
            commercial?.leads
              ? commercial.leads.due > 0
                ? `${plural(commercial.leads.due, "com próximo passo vencido", "com próximo passo vencido")}`
                : "Todos com o próximo passo em dia"
              : "Sem dados de leads"
          }
          tone={commercial?.leads?.due ? "warning" : "neutral"}
          loading={overview.commercial.isLoading}
        />
        <Kpi
          href="/campaigns"
          label="Campanhas rodando"
          value={runningCampaigns !== null ? String(runningCampaigns) : NO_DATA}
          helper={
            cockpit
              ? awaitingApproval > 0
                ? `${plural(awaitingApproval, "aguardando aprovação", "aguardando aprovação")}`
                : "Nenhuma aguardando aprovação"
              : "Sem dados de campanhas"
          }
          tone={awaitingApproval > 0 ? "warning" : "neutral"}
          loading={Boolean(overview.cockpit?.isLoading)}
        />
        <Kpi
          className="col-span-2 lg:col-span-1"
          href="/devices"
          label="Chips conectados"
          value={
            technology ? `${technology.devices.connected} de ${technology.devices.total}` : NO_DATA
          }
          helper={technology ? "WhatsApp conectado e enviando" : "Sem dados de chips"}
          badge={chipsBadge}
          loading={overview.technology.isLoading}
        />
      </section>

      <AttentionList overview={overview} />

      <section
        aria-label="Funil e campanhas"
        className="grid grid-cols-[minmax(0,1fr)] gap-4 lg:grid-cols-2"
      >
        <FunnelSummary overview={overview} />
        <RunningCampaigns overview={overview} />
      </section>
    </div>
  );
}
