import { keepPreviousData, useQuery } from "@tanstack/react-query";
import {
  AlertTriangle,
  Banknote,
  Bot,
  CheckCircle2,
  Megaphone,
  ReceiptText,
  RefreshCw,
  Smartphone,
  TrendingUp,
  UsersRound,
  type LucideIcon,
} from "lucide-react";
import { useState } from "react";
import { Link } from "react-router-dom";
import { Button } from "@/components/ui/button";
import { Skeleton } from "@/components/ui/skeleton";
import { EmptyState, ErrorState, GlassCard, PageHeader } from "@/components/eva";
import { FILTER_BAR_DEFAULT, FilterBar, type FilterBarValue } from "@/components/eva/ds";
import { RoasPanel } from "@/components/eva/RoasPanel";
import { useAuthStore } from "@/stores/authStore";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import { fetchCockpitSnapshot, ratePercent } from "@/lib/eva/cockpit";
import {
  OWNER_FILTER_OPTIONS,
  cockpitFilterParams,
  useDiretoriaProducts,
} from "@/lib/eva/diretoria-filters";
import { fetchDiretoriaAtencao } from "@/lib/eva/diretoria-atencao";
import { RECONCILIATION_LIST_HREF } from "@/lib/eva/finance/reconciliation-alerts";
import { formatMoneyCents, formatPercent } from "@/lib/eva/v11/format";
import { cn } from "@/lib/utils";

type Tone = "danger" | "success" | "warning";

const TONE_CLASS: Record<Tone, string> = {
  danger: "text-destructive",
  success: "text-success",
  warning: "text-warning",
};

function Tile({
  label,
  value,
  helper,
  tone,
  href,
}: {
  label: string;
  value: string;
  helper?: string;
  tone?: Tone;
  href?: string;
}) {
  const body = (
    <div
      className={cn(
        "h-full rounded-2xl border border-border/60 bg-background/40 p-3",
        href && "transition hover:border-primary/40 hover:bg-primary/[0.03]",
      )}
    >
      <p className="text-xs font-medium text-muted-foreground">{label}</p>
      <p className={cn("mt-1 text-xl font-semibold tabular-nums", tone && TONE_CLASS[tone])}>
        {value}
      </p>
      {helper ? <p className="mt-0.5 text-xs text-muted-foreground">{helper}</p> : null}
    </div>
  );
  return href ? (
    <Link to={href} className="block min-h-11" aria-label={`${label}: ${value}. ${helper ?? ""}`}>
      {body}
    </Link>
  ) : (
    body
  );
}

function Section({
  title,
  icon: Icon,
  children,
  className,
}: {
  title: string;
  icon: LucideIcon;
  children: React.ReactNode;
  className?: string;
}) {
  return (
    <GlassCard className={cn("space-y-3 p-4", className)}>
      <h2 className="flex items-center gap-2 text-sm font-semibold">
        <Icon className="size-4 text-primary" aria-hidden="true" />
        {title}
      </h2>
      {children}
    </GlassCard>
  );
}

function AlertLink({
  to,
  tone,
  children,
}: {
  to: string;
  tone: "warning" | "danger";
  children: React.ReactNode;
}) {
  return (
    <li>
      <Link
        to={to}
        className={cn(
          "flex min-h-11 items-center justify-between gap-3 rounded-xl border px-3 py-2",
          tone === "danger"
            ? "border-destructive/40 bg-destructive/10 text-foreground"
            : "border-warning/40 bg-warning/10 text-foreground",
        )}
      >
        <span>{children}</span>
        <span aria-hidden="true">›</span>
      </Link>
    </li>
  );
}

const plural = (value: number, one: string, many: string) => `${value} ${value === 1 ? one : many}`;

export default function CockpitV11Page() {
  const { user } = useAuthStore();
  const empresaId = user ? getSelectedEmpresaId(user.id) : null;
  const [filters, setFilters] = useState<FilterBarValue>({ ...FILTER_BAR_DEFAULT });
  const products = useDiretoriaProducts();
  const params = cockpitFilterParams(filters);

  const query = useQuery({
    queryKey: ["eva-cockpit", empresaId, params],
    enabled: Boolean(empresaId),
    staleTime: 30_000,
    refetchInterval: 60_000,
    placeholderData: keepPreviousData,
    queryFn: () => fetchCockpitSnapshot(empresaId as string, params),
  });

  // Contagens que o Cockpit (RLS de quem chama) não lê: cortesia, degustação, carência, notas
  // fiscais e chips aquecendo. Não dependem dos filtros.
  const atencao = useQuery({
    queryKey: ["eva-diretoria-atencao", empresaId],
    enabled: Boolean(empresaId),
    staleTime: 30_000,
    refetchInterval: 60_000,
    retry: false,
    queryFn: () => fetchDiretoriaAtencao(empresaId as string),
  });

  const header = (
    <PageHeader
      eyebrow="Dono"
      title="Cockpit"
      description="A Eva está vendendo? O que precisa de você agora."
      actions={
        <Button
          variant="outline"
          size="sm"
          onClick={() => {
            void query.refetch();
            void atencao.refetch();
          }}
          disabled={!empresaId || query.isFetching}
        >
          <RefreshCw className={cn("mr-2 size-4", query.isFetching && "animate-spin")} />
          Atualizar
        </Button>
      }
    />
  );

  if (!empresaId) {
    return (
      <div className="space-y-4">
        {header}
        <EmptyState title="Selecione uma empresa" description="O cockpit é por empresa." />
      </div>
    );
  }
  if (query.isError) {
    return (
      <div className="space-y-4">
        {header}
        <ErrorState
          title="Não foi possível carregar o cockpit"
          description="Tente atualizar. Se continuar, a saúde dos sistemas mostra o motivo."
        />
      </div>
    );
  }
  const data = query.data;
  if (!data) {
    return (
      <div className="space-y-4">
        {header}
        <Skeleton className="h-40 w-full" />
        <Skeleton className="h-40 w-full" />
      </div>
    );
  }

  const { sales, salesCount, funnel, recurring, delinquency, chips, pendingApprovals } = data;
  const attention = atencao.data;
  // O atraso pode vir de meses anteriores: a taxa é sobre tudo o que já venceu até hoje.
  const delinquencyRate = ratePercent(delinquency.overdueCents, delinquency.billedToDateCents);
  // Os passos do funil são contagens da mesma janela, não uma coorte: acima de 100% a razão
  // não diz nada (ex.: PIX gerados de clientes que já estavam na base), então não aparece.
  const pct = (part: number, total: number) => {
    const rate = ratePercent(part, total);
    return rate === null || rate > 100 ? undefined : `${formatPercent(rate)} do passo anterior`;
  };
  const needsYou =
    pendingApprovals.campaigns > 0 ||
    chips.down > 0 ||
    Boolean(
      attention &&
      (attention.courtesy.ending7d > 0 ||
        attention.overdue.suspended > 0 ||
        attention.nfse.error > 0 ||
        attention.trial.identityReview > 0 ||
        attention.financeReconciliation.open > 0 ||
        attention.dataQualityOpen > 0),
    );
  const filtered =
    params.productId !== null || params.channel !== null || params.ownerKind !== null;

  return (
    <div className="mx-auto w-full max-w-6xl space-y-4">
      {header}

      <FilterBar
        value={filters}
        onChange={setFilters}
        empresaOptions={products.data ?? []}
        donoOptions={OWNER_FILTER_OPTIONS}
        empresaLabel="Produto"
        empresaAllLabel="Todos os produtos"
        hide={["status"]}
      />
      {filtered ? (
        <p role="status" className="text-xs text-muted-foreground">
          Os filtros de produto, canal e dono valem para vendas, funil, faturado e inadimplência.
          Chips, campanhas e aprovações mostram sempre a empresa inteira.
        </p>
      ) : null}

      <Section title="Precisa de você" icon={needsYou ? AlertTriangle : CheckCircle2}>
        {needsYou ? (
          <ul className="grid gap-2 text-sm lg:grid-cols-2">
            {pendingApprovals.items.map((item) => (
              <AlertLink key={item.campaign_id} to="/campaigns" tone="warning">
                Campanha aguardando aprovação: {item.name ?? "sem nome"}
              </AlertLink>
            ))}
            {pendingApprovals.campaigns > pendingApprovals.items.length ? (
              <li className="text-xs text-muted-foreground">
                +{pendingApprovals.campaigns - pendingApprovals.items.length} aguardando
              </li>
            ) : null}
            {chips.down > 0 ? (
              <AlertLink to="/devices" tone="danger">
                {chips.down} {chips.down === 1 ? "chip caído" : "chips caídos"}
              </AlertLink>
            ) : null}
            {attention && attention.courtesy.ending7d > 0 ? (
              <AlertLink to="/crm/clientes" tone="warning">
                {plural(attention.courtesy.ending7d, "cortesia vence", "cortesias vencem")} em até 7
                dias: estender, encerrar, cobrar ou marcar paga por fora
              </AlertLink>
            ) : null}
            {attention && attention.overdue.suspended > 0 ? (
              <AlertLink to="/crm/clientes" tone="danger">
                {plural(attention.overdue.suspended, "contrato suspenso", "contratos suspensos")}{" "}
                por atraso (passou da carência de {attention.overdue.graceDays} dias)
              </AlertLink>
            ) : null}
            {attention && attention.nfse.error > 0 ? (
              <AlertLink to="/financeiro/notas-fiscais" tone="danger">
                {plural(attention.nfse.error, "nota fiscal com erro", "notas fiscais com erro")}
              </AlertLink>
            ) : null}
            {attention && attention.trial.identityReview > 0 ? (
              <AlertLink to="/crm/clientes" tone="warning">
                {plural(attention.trial.identityReview, "degustação espera", "degustações esperam")}{" "}
                revisão de identidade
              </AlertLink>
            ) : null}
            {attention && attention.financeReconciliation.open > 0 ? (
              <AlertLink
                to={RECONCILIATION_LIST_HREF}
                tone={
                  attention.financeReconciliation.blocking +
                    attention.financeReconciliation.errors >
                  0
                    ? "danger"
                    : "warning"
                }
              >
                {plural(
                  attention.financeReconciliation.open,
                  "divergência na conciliação do financeiro",
                  "divergências na conciliação do financeiro",
                )}
              </AlertLink>
            ) : null}
            {attention && attention.dataQualityOpen > 0 ? (
              <AlertLink to="/clinica" tone="warning">
                {plural(
                  attention.dataQualityOpen,
                  "pendência de dados aberta",
                  "pendências de dados abertas",
                )}{" "}
                (cadastro e clínica)
              </AlertLink>
            ) : null}
          </ul>
        ) : (
          <p className="text-sm text-muted-foreground">Nada esperando por você.</p>
        )}
      </Section>

      <Section title="Vendas (PIX confirmados)" icon={TrendingUp}>
        <div className="grid grid-cols-2 gap-2 sm:grid-cols-4">
          <Tile
            label="Hoje"
            value={formatMoneyCents(sales.todayCents)}
            helper={`${salesCount.today} vendas`}
          />
          <Tile
            label="Semana"
            value={formatMoneyCents(sales.weekCents)}
            helper={`${salesCount.week} vendas`}
          />
          <Tile
            label="Mês"
            value={formatMoneyCents(sales.monthCents)}
            helper={`${salesCount.month} vendas`}
          />
          <Tile
            label="No período"
            value={formatMoneyCents(sales.periodCents)}
            helper={`${salesCount.period} vendas`}
          />
        </div>
      </Section>

      <div className="grid gap-4 lg:grid-cols-2">
        <Section title="Dinheiro" icon={Banknote}>
          <div className="grid grid-cols-2 gap-2">
            <Tile
              label="Faturado no mês (contratos ativos)"
              value={formatMoneyCents(recurring.monthCents)}
              helper={`${recurring.activeContracts} contratos ativos`}
            />
            <Tile
              label="Inadimplência"
              value={formatMoneyCents(delinquency.overdueCents)}
              helper={`${delinquency.overdueCount} parcelas${delinquencyRate === null ? "" : ` · ${formatPercent(delinquencyRate)} do já vencido`}`}
              tone={delinquency.overdueCount > 0 ? "danger" : "success"}
            />
          </div>
        </Section>

        <Section title="Chips" icon={Smartphone}>
          <div className="grid grid-cols-1 gap-2 sm:grid-cols-2 xl:grid-cols-3">
            <Tile label="Conectados" value={String(chips.healthy)} tone="success" href="/devices" />
            <Tile
              label="Aquecendo"
              value={attention ? String(attention.chips.warming) : "—"}
              href="/warmup"
            />
            <Tile
              label="Caídos"
              value={String(chips.down)}
              tone={chips.down > 0 ? "danger" : undefined}
              href="/devices"
            />
          </div>
        </Section>
      </div>

      <Section
        title={`Funil do período (${funnel.days} ${funnel.days === 1 ? "dia" : "dias"})`}
        icon={Megaphone}
      >
        <div className="grid grid-cols-2 gap-2 sm:grid-cols-5">
          <Tile label="Disparos" value={String(funnel.sent)} />
          <Tile
            label="Respostas"
            value={String(funnel.replied)}
            helper={pct(funnel.replied, funnel.sent)}
          />
          <Tile
            label="Cadastros"
            value={String(funnel.signups)}
            helper={pct(funnel.signups, funnel.replied)}
          />
          <Tile
            label="PIX gerados"
            value={String(funnel.pixGenerated)}
            helper={pct(funnel.pixGenerated, funnel.signups)}
          />
          <Tile
            label="PIX pagos"
            value={String(funnel.pixPaid)}
            helper={pct(funnel.pixPaid, funnel.pixGenerated)}
          />
        </div>
      </Section>

      <Section title="Clientes e cobrança" icon={UsersRound}>
        {attention ? (
          <div className="grid grid-cols-2 gap-2 sm:grid-cols-3 lg:grid-cols-5">
            <Tile
              label="Cortesias ativas"
              value={String(attention.courtesy.active)}
              helper={`${attention.courtesy.ending7d} vencem em 7 dias`}
              tone={attention.courtesy.ending7d > 0 ? "warning" : undefined}
              href="/crm/clientes"
            />
            <Tile
              label="Paga por fora"
              value={String(attention.courtesy.paidExternally)}
              helper="Sem cobrança pela Eva"
              href="/crm/clientes"
            />
            <Tile
              label="Degustações ativas"
              value={String(attention.trial.active)}
              helper={`${attention.trial.waitingPortal} aguardando o portal`}
              href="/crm/clientes"
            />
            <Tile
              label="Em carência"
              value={String(attention.overdue.inGrace)}
              helper={`${attention.overdue.suspended} suspensos · carência de ${attention.overdue.graceDays} dias`}
              tone={attention.overdue.suspended > 0 ? "danger" : undefined}
              href="/crm/clientes"
            />
            <Tile
              label="Notas fiscais com erro"
              value={String(attention.nfse.error)}
              helper={`${attention.nfse.pending} na fila · ${attention.nfse.issuedMonth} emitidas no mês`}
              tone={attention.nfse.error > 0 ? "danger" : undefined}
              href="/financeiro/notas-fiscais"
            />
          </div>
        ) : atencao.isLoading ? (
          <Skeleton className="h-20 w-full" />
        ) : (
          <p className="flex items-center gap-2 text-sm text-muted-foreground">
            <ReceiptText className="size-4" aria-hidden="true" />
            As contagens de cortesia, degustação, carência e notas fiscais não chegaram agora. Use
            Atualizar.
          </p>
        )}
      </Section>

      <Link
        to="/crm/aquisicao"
        className="flex min-h-11 items-center justify-between rounded-xl border border-border/70 px-3 text-sm"
      >
        <span>Anúncios, conexões e leads: abrir Aquisição</span>
        <span aria-hidden="true">›</span>
      </Link>

      <Section title="Campanhas ativas" icon={Megaphone}>
        {data.campaigns.length === 0 ? (
          <p className="text-sm text-muted-foreground">Nenhuma campanha rodando.</p>
        ) : (
          <ul className="space-y-2">
            {data.campaigns.map((campaign) => {
              const rate = ratePercent(campaign.replied_count, campaign.sent_count);
              return (
                <li
                  key={campaign.id}
                  className="flex flex-col gap-1 rounded-xl border border-border/60 px-3 py-2 text-sm sm:flex-row sm:items-center sm:justify-between sm:gap-3"
                >
                  <span className="min-w-0 truncate font-medium">{campaign.name}</span>
                  <span className="shrink-0 text-xs text-muted-foreground sm:text-right">
                    {campaign.sent_count}/{campaign.total_contacts} enviados ·{" "}
                    {rate === null ? "sem conversão" : `${formatPercent(rate)} respostas`}
                  </span>
                </li>
              );
            })}
          </ul>
        )}
      </Section>

      <RoasPanel />

      <Section title="Custo de IA" icon={Bot}>
        {data.aiCostCents === null ? (
          <p className="text-sm text-muted-foreground">
            Ainda não há medição do custo de IA neste período.
          </p>
        ) : (
          <Tile label="Custo de IA" value={formatMoneyCents(data.aiCostCents)} />
        )}
      </Section>
    </div>
  );
}
