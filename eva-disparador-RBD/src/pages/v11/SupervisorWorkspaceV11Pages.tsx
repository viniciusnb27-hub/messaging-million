import { useMemo, useState, type ReactNode } from "react";
import {
  AlertTriangle,
  BookLock,
  BriefcaseBusiness,
  CalendarClock,
  CircleDollarSign,
  Clock3,
  Search,
  ShieldCheck,
  Target,
  TrendingUp,
  UserRoundCheck,
  UsersRound,
} from "lucide-react";
import {
  EmptyState,
  ErrorState,
  GlassCard,
  MetricCard,
  PageHeader,
  StatusBadge,
  SurfaceHint,
} from "@/components/eva";
import {
  V11ReadModelEmpty,
  V11ReadModelError,
  V11ReadModelLoading,
} from "@/components/eva/V11ReadModelState";
import {
  ActionHistoryCard,
  QuickRepliesCard,
  TeamRankingCard,
} from "@/components/eva/SellerToolsPanels";
import { NovaVendaButton } from "@/components/eva/NovaVendaDialog";
import { Input } from "@/components/ui/input";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  useEvaSupervisorCommercialSummary,
  useEvaSupervisorCustomerList,
} from "@/hooks/useEvaSupervisorCommercial";
import { formatMoneyCents, formatPercent } from "@/lib/eva/v11/format";
import type {
  EvaSupervisorCommercialSeller,
  EvaSupervisorCommercialView,
} from "@/lib/eva/v11/supervisor-commercial";

function formatPeriodMonth(value: string | null) {
  if (!value) return "Período atual";
  const date = new Date(`${value.slice(0, 10)}T12:00:00`);
  return Number.isNaN(date.getTime())
    ? value
    : new Intl.DateTimeFormat("pt-BR", { month: "long", year: "numeric" }).format(date);
}

function nullableCount(value: number | null) {
  return value === null ? "—" : value;
}

function attainmentTone(value: number) {
  if (value >= 100) return "success" as const;
  if (value >= 70) return "info" as const;
  return "warning" as const;
}

function teamLabel(summary: EvaSupervisorCommercialView) {
  if (!summary.teams.length) return "Equipe autorizada";
  if (summary.teams.length === 1) return summary.teams[0].name;
  return `${summary.teams.length} equipes autorizadas`;
}

function SupervisorPageHeader({
  title,
  description,
  summary,
  novaVenda = false,
}: {
  title: string;
  description: string;
  summary: EvaSupervisorCommercialView;
  /** Mostra o botão "Nova venda" (some sozinho com a flag eva.vendedor_nova_venda desligada). */
  novaVenda?: boolean;
}) {
  return (
    <PageHeader
      eyebrow="Supervisão comercial"
      title={title}
      description={description}
      meta={[
        { label: "Equipe", value: teamLabel(summary), tone: "success" },
        { label: "Período", value: formatPeriodMonth(summary.periodMonth), tone: "neutral" },
      ]}
      actions={
        <>
          {novaVenda ? <NovaVendaButton /> : null}
          <StatusBadge tone="info" icon={<ShieldCheck className="size-3.5" aria-hidden="true" />}>
            Somente leitura
          </StatusBadge>
        </>
      }
    />
  );
}

function SupervisorSummaryBoundary({
  children,
}: {
  children: (summary: EvaSupervisorCommercialView) => ReactNode;
}) {
  const summary = useEvaSupervisorCommercialSummary();

  if (summary.isLoading) return <V11ReadModelLoading />;
  if (summary.isError) {
    return (
      <V11ReadModelError
        message="O resumo da sua equipe não chegou agora. A EVA não mostra dados de outras equipes no lugar."
        onRetry={() => void summary.refetch()}
      />
    );
  }
  if (!summary.data) {
    return (
      <V11ReadModelEmpty description="A equipe autorizada ainda não possui um resumo comercial para este período." />
    );
  }

  return <>{children(summary.data)}</>;
}

function SellerIdentity({ seller }: { seller: EvaSupervisorCommercialSeller }) {
  return (
    <div className="min-w-0">
      <p className="truncate font-semibold text-foreground">{seller.name}</p>
      <p className="mt-1 truncate text-xs text-muted-foreground">
        {seller.teamName ?? "Equipe autorizada"}
      </p>
    </div>
  );
}

function ProgressBar({ value, label }: { value: number; label: string }) {
  const bounded = Math.max(0, Math.min(value, 100));
  return (
    <div className="space-y-2">
      <div className="flex items-center justify-between gap-3 text-xs text-muted-foreground">
        <span>{label}</span>
        <span className="font-semibold tabular-nums text-foreground">{formatPercent(value)}</span>
      </div>
      <div
        className="h-2 overflow-hidden rounded-full bg-muted"
        role="progressbar"
        aria-label={label}
        aria-valuemin={0}
        aria-valuemax={100}
        aria-valuenow={Math.round(bounded)}
      >
        <div
          className="h-full rounded-full bg-primary transition-[width] duration-300"
          style={{ width: `${bounded}%` }}
        />
      </div>
    </div>
  );
}

export function SupervisorOverviewV11Page() {
  return (
    <SupervisorSummaryBoundary>
      {(summary) => {
        const prioritized = [...summary.sellers]
          .sort(
            (left, right) =>
              (right.overdueActions ?? -1) - (left.overdueActions ?? -1) ||
              right.openLeads - left.openLeads,
          )
          .slice(0, 5);

        return (
          <div className="space-y-6 pb-10">
            <SupervisorPageHeader
              title="Central de Supervisão"
              description="Leitura objetiva da equipe autorizada: carga comercial, ritmo do mês e pontos que merecem acompanhamento humano."
              summary={summary}
            />

            <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
              <MetricCard
                label="Atingimento da equipe"
                value={
                  summary.totals.targetCents > 0
                    ? formatPercent(summary.totals.attainmentPercent)
                    : "Sem meta"
                }
                helper={
                  summary.totals.targetCents > 0
                    ? `${formatMoneyCents(summary.totals.actualCents)} de ${formatMoneyCents(summary.totals.targetCents)}`
                    : `${formatMoneyCents(summary.totals.actualCents)} produzidos; meta do mês não definida`
                }
                icon={Target}
                tone={attainmentTone(summary.totals.attainmentPercent)}
              />
              <MetricCard
                label="Oportunidades abertas"
                value={summary.totals.openLeads}
                helper="Somente das equipes sob sua responsabilidade"
                icon={BriefcaseBusiness}
                tone="info"
              />
              <MetricCard
                label="Ações vencidas"
                value={nullableCount(summary.totals.overdueActions)}
                helper="Ações com prazo vencido na equipe"
                icon={AlertTriangle}
                tone={(summary.totals.overdueActions ?? 0) > 0 ? "warning" : "neutral"}
              />
              <MetricCard
                label="Vendedoras na equipe"
                value={summary.sellers.length}
                helper={teamLabel(summary)}
                icon={UsersRound}
                tone="success"
              />
            </section>

            <div className="grid gap-4 xl:grid-cols-[minmax(0,1.2fr)_minmax(20rem,0.8fr)]">
              <GlassCard className="overflow-hidden p-0">
                <div className="border-b border-border/70 px-5 py-4 sm:px-6">
                  <h2 className="text-lg font-semibold">Acompanhamento da equipe</h2>
                  <p className="mt-1 text-sm text-muted-foreground">
                    Ordem por pendências vencidas e carga aberta, sem reatribuição ou comando.
                  </p>
                </div>
                {prioritized.length ? (
                  <div className="divide-y divide-border/60">
                    {prioritized.map((seller) => (
                      <div
                        key={`${seller.teamId ?? "team"}-${seller.userId}`}
                        className="grid gap-3 px-5 py-4 sm:grid-cols-[minmax(0,1fr)_auto_auto] sm:items-center sm:px-6"
                      >
                        <SellerIdentity seller={seller} />
                        <div className="text-sm text-muted-foreground">
                          <strong className="text-foreground">{seller.openLeads}</strong> abertas
                        </div>
                        <StatusBadge
                          tone={(seller.overdueActions ?? 0) > 0 ? "warning" : "neutral"}
                        >
                          {seller.overdueActions === null
                            ? "SLA aguardando"
                            : `${seller.overdueActions} vencida(s)`}
                        </StatusBadge>
                      </div>
                    ))}
                  </div>
                ) : (
                  <div className="p-5 sm:p-6">
                    <SurfaceHint
                      title="Sem movimento na equipe"
                      description="Quando a equipe tiver membros e atividade comercial, o acompanhamento aparece aqui."
                    />
                  </div>
                )}
              </GlassCard>

              <GlassCard className="space-y-5 p-5 sm:p-6">
                <div>
                  <p className="text-xs font-semibold uppercase tracking-[0.24em] text-primary/80">
                    Ritmo do mês
                  </p>
                  <h2 className="mt-2 text-lg font-semibold">Meta e produção confirmada</h2>
                  <p className="mt-1 text-sm leading-6 text-muted-foreground">
                    Esta tela não calcula comissão nem consulta o Financeiro; serve só para
                    acompanhar.
                  </p>
                </div>
                <ProgressBar value={summary.totals.attainmentPercent} label="Atingimento" />
                <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-1">
                  <div className="eva-chip-surface rounded-[1.1rem] p-4">
                    <p className="text-xs text-muted-foreground">Produção no período</p>
                    <p className="mt-1 text-xl font-semibold tabular-nums">
                      {formatMoneyCents(summary.totals.actualCents)}
                    </p>
                  </div>
                  <div className="eva-chip-surface rounded-[1.1rem] p-4">
                    <p className="text-xs text-muted-foreground">Meta da equipe</p>
                    <p className="mt-1 text-xl font-semibold tabular-nums">
                      {formatMoneyCents(summary.totals.targetCents)}
                    </p>
                  </div>
                </div>
              </GlassCard>
            </div>
          </div>
        );
      }}
    </SupervisorSummaryBoundary>
  );
}

export function SupervisorWorkV11Page() {
  return (
    <SupervisorSummaryBoundary>
      {(summary) => {
        const sellers = [...summary.sellers].sort(
          (left, right) =>
            (right.overdueActions ?? -1) - (left.overdueActions ?? -1) ||
            right.openLeads - left.openLeads,
        );

        return (
          <div className="space-y-6 pb-10">
            <SupervisorPageHeader
              title="Trabalho da equipe"
              description="Fila de acompanhamento, somente leitura, com o trabalho da sua equipe."
              summary={summary}
            />

            <section className="grid gap-4 md:grid-cols-3">
              <MetricCard
                label="Ações vencidas"
                value={nullableCount(summary.totals.overdueActions)}
                helper="Prioridade de acompanhamento"
                icon={Clock3}
                tone={(summary.totals.overdueActions ?? 0) > 0 ? "warning" : "neutral"}
              />
              <MetricCard
                label="Próximas 24 horas"
                value={nullableCount(summary.totals.dueSoonActions)}
                helper="Compromissos próximos"
                icon={CalendarClock}
                tone="info"
              />
              <MetricCard
                label="Carga comercial aberta"
                value={summary.totals.openLeads}
                helper="Oportunidades das equipes autorizadas"
                icon={BriefcaseBusiness}
                tone="success"
              />
            </section>

            <GlassCard className="overflow-hidden p-0">
              <div className="flex flex-wrap items-start justify-between gap-3 border-b border-border/70 px-5 py-4 sm:px-6">
                <div>
                  <h2 className="text-lg font-semibold">Carga por vendedora</h2>
                  <p className="mt-1 text-sm text-muted-foreground">
                    Nenhuma reatribuição, mensagem ou atualização pode ser feita nesta tela.
                  </p>
                </div>
                <StatusBadge tone="neutral">Efeitos externos: OFF</StatusBadge>
              </div>
              {sellers.length ? (
                <div className="divide-y divide-border/60">
                  {sellers.map((seller) => (
                    <div
                      key={`${seller.teamId ?? "team"}-${seller.userId}`}
                      className="grid gap-4 px-5 py-4 md:grid-cols-[minmax(0,1fr)_repeat(3,minmax(7rem,auto))] md:items-center sm:px-6"
                    >
                      <SellerIdentity seller={seller} />
                      <WorkMetric label="Abertas" value={seller.openLeads} />
                      <WorkMetric label="Vencidas" value={seller.overdueActions} />
                      <WorkMetric label="Próximas" value={seller.dueSoonActions} />
                    </div>
                  ))}
                </div>
              ) : (
                <div className="p-5 sm:p-6">
                  <SurfaceHint
                    title="Sem trabalho em aberto"
                    description="A equipe ainda não tem membros ou trabalho comercial neste período."
                  />
                </div>
              )}
            </GlassCard>
          </div>
        );
      }}
    </SupervisorSummaryBoundary>
  );
}

function WorkMetric({ label, value }: { label: string; value: number | null }) {
  return (
    <div className="eva-chip-surface rounded-[1rem] px-3 py-2 md:text-center">
      <p className="text-[0.68rem] uppercase tracking-[0.14em] text-muted-foreground">{label}</p>
      <p className="mt-1 font-semibold tabular-nums text-foreground">
        {value === null ? "—" : value}
      </p>
    </div>
  );
}

export function SupervisorTeamV11Page() {
  return (
    <SupervisorSummaryBoundary>
      {(summary) => (
        <div className="space-y-6 pb-10">
          <SupervisorPageHeader
            title="Equipe"
            description="Pessoas e indicadores comerciais limitados às equipes ativas atribuídas à Supervisora."
            summary={summary}
          />

          <section className="grid gap-4 md:grid-cols-3">
            <MetricCard
              label="Vendedoras"
              value={summary.sellers.length}
              helper={teamLabel(summary)}
              icon={UserRoundCheck}
              tone="success"
            />
            <MetricCard
              label="Clientes ativos"
              value={nullableCount(summary.totals.activeCustomers)}
              helper="Quando houver dados da equipe"
              icon={UsersRound}
              tone="info"
            />
            <MetricCard
              label="Oportunidades abertas"
              value={summary.totals.openLeads}
              helper="Total da equipe"
              icon={BriefcaseBusiness}
              tone="neutral"
            />
          </section>

          {summary.sellers.length ? (
            <section className="grid gap-4 lg:grid-cols-2 2xl:grid-cols-3">
              {summary.sellers.map((seller) => (
                <GlassCard
                  key={`${seller.teamId ?? "team"}-${seller.userId}`}
                  className="space-y-5 p-5"
                >
                  <div className="flex items-start justify-between gap-3">
                    <SellerIdentity seller={seller} />
                    <StatusBadge tone={(seller.overdueActions ?? 0) > 0 ? "warning" : "success"}>
                      {seller.overdueActions === null
                        ? "SLA pendente"
                        : seller.overdueActions > 0
                          ? `${seller.overdueActions} vencida(s)`
                          : "Em dia"}
                    </StatusBadge>
                  </div>
                  <div className="grid grid-cols-2 gap-3">
                    <CompactMetric label="Oportunidades" value={seller.openLeads} />
                    <CompactMetric
                      label="Clientes"
                      value={seller.activeCustomers === null ? "—" : seller.activeCustomers}
                    />
                    <CompactMetric
                      label="Produção"
                      value={formatMoneyCents(seller.productionCents)}
                    />
                    <CompactMetric
                      label="Vendas"
                      value={seller.salesCount === null ? "—" : seller.salesCount}
                    />
                  </div>
                  {seller.attainmentPercent !== null ? (
                    <ProgressBar value={seller.attainmentPercent} label="Atingimento individual" />
                  ) : (
                    <p className="text-xs leading-5 text-muted-foreground">
                      Meta individual ainda não definida.
                    </p>
                  )}
                </GlassCard>
              ))}
            </section>
          ) : (
            <EmptyState
              icon={UsersRound}
              title="Equipe sem membros ativos"
              description="Nenhuma vendedora está vinculada à sua equipe neste momento."
            />
          )}

          <SupervisorToolsSection />
        </div>
      )}
    </SupervisorSummaryBoundary>
  );
}

/** Ranking, quick replies and "who did what" for the supervisor's own team (each card hides while its flag is off). */
function SupervisorToolsSection() {
  const empresaId = useEvaV11Runtime().data?.empresaId;
  if (!empresaId) return null;
  return (
    <div className="space-y-6">
      <TeamRankingCard empresaId={empresaId} />
      <QuickRepliesCard empresaId={empresaId} />
      <ActionHistoryCard empresaId={empresaId} />
    </div>
  );
}

function CompactMetric({ label, value }: { label: string; value: string | number }) {
  return (
    <div className="eva-chip-surface rounded-[1rem] p-3">
      <p className="text-xs text-muted-foreground">{label}</p>
      <p className="mt-1 font-semibold tabular-nums text-foreground">{value}</p>
    </div>
  );
}

export function SupervisorCustomersV11Page() {
  return (
    <SupervisorSummaryBoundary>
      {(summary) => <SupervisorCustomersContent summary={summary} />}
    </SupervisorSummaryBoundary>
  );
}

function SupervisorCustomersContent({ summary }: { summary: EvaSupervisorCommercialView }) {
  const customers = useEvaSupervisorCustomerList();
  const [query, setQuery] = useState("");
  const filtered = useMemo(() => {
    const needle = query.trim().toLocaleLowerCase("pt-BR");
    if (!needle) return customers.data?.items ?? [];
    return (customers.data?.items ?? []).filter((customer) =>
      [customer.name, customer.sellerName ?? "", customer.lifecycleStatus ?? ""].some((value) =>
        value.toLocaleLowerCase("pt-BR").includes(needle),
      ),
    );
  }, [customers.data?.items, query]);

  return (
    <div className="space-y-6 pb-10">
      <SupervisorPageHeader
        title="Clientes da equipe"
        description="Lista mínima, paginada e restrita aos clientes atribuídos às equipes sob sua responsabilidade."
        summary={summary}
        novaVenda
      />

      {customers.isLoading ? <V11ReadModelLoading /> : null}
      {customers.isError ? (
        <ErrorState
          code="SCOPE"
          title="Lista de clientes protegida"
          description="A lista de clientes da sua equipe não chegou agora. A EVA não mostra clientes de outras equipes no lugar."
          actions={[
            {
              label: "Tentar novamente",
              onClick: () => void customers.refetch(),
              variant: "outline",
            },
          ]}
        />
      ) : null}
      {!customers.isLoading && !customers.isError ? (
        <>
          <GlassCard className="p-4 sm:p-5">
            <div className="relative max-w-xl">
              <Search
                className="pointer-events-none absolute left-3 top-1/2 size-4 -translate-y-1/2 text-muted-foreground"
                aria-hidden="true"
              />
              <Input
                value={query}
                onChange={(event) => setQuery(event.target.value)}
                placeholder="Buscar cliente, vendedora ou status"
                aria-label="Buscar clientes da equipe"
                className="pl-9"
              />
            </div>
          </GlassCard>

          {filtered.length ? (
            <GlassCard className="overflow-hidden p-0">
              <div className="border-b border-border/70 px-5 py-4 sm:px-6">
                <h2 className="text-lg font-semibold">Carteira supervisionada</h2>
                <p className="mt-1 text-sm text-muted-foreground">
                  Sem telefone, e-mail, edição, transferência ou ação externa nesta primeira
                  entrega.
                </p>
              </div>
              <div className="divide-y divide-border/60">
                {filtered.map((customer) => (
                  <article
                    key={customer.id}
                    className="grid gap-4 px-5 py-4 lg:grid-cols-[minmax(0,1fr)_minmax(10rem,0.4fr)_auto] lg:items-center sm:px-6"
                  >
                    <div className="min-w-0">
                      <div className="flex flex-wrap items-center gap-2">
                        <h3 className="truncate font-semibold">{customer.name}</h3>
                        {customer.lifecycleStatus ? (
                          <StatusBadge tone="info">{customer.lifecycleStatus}</StatusBadge>
                        ) : null}
                      </div>
                      <p className="mt-1 text-xs text-muted-foreground">
                        Responsável: {customer.sellerName ?? "Vendedora da equipe"}
                      </p>
                    </div>
                    <div className="text-sm text-muted-foreground">
                      {customer.nextActionAt
                        ? `Próxima ação ${new Date(customer.nextActionAt).toLocaleString("pt-BR")}`
                        : "Sem próxima ação definida"}
                    </div>
                    <p className="font-semibold tabular-nums">
                      {customer.opportunityValueCents === null
                        ? "Valor indisponível"
                        : formatMoneyCents(customer.opportunityValueCents)}
                    </p>
                  </article>
                ))}
              </div>
            </GlassCard>
          ) : (
            <EmptyState
              icon={UsersRound}
              title="Nenhum cliente neste recorte"
              description="Nenhum cliente encontrado para a busca ou para as equipes sob sua responsabilidade."
            />
          )}
        </>
      ) : null}
    </div>
  );
}

export function SupervisorSalesV11Page() {
  return (
    <SupervisorSummaryBoundary>
      {(summary) => {
        const sellers = [...summary.sellers].sort(
          (left, right) => right.productionCents - left.productionCents,
        );
        return (
          <div className="space-y-6 pb-10">
            <SupervisorPageHeader
              title="Vendas da equipe"
              description="Produção comercial agregada e por vendedora, sem reabrir a ponte financeira ou calcular pagamentos."
              summary={summary}
            />

            <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
              <MetricCard
                label="Produção da equipe"
                value={formatMoneyCents(summary.totals.actualCents)}
                helper="Valor confirmado no resumo comercial"
                icon={CircleDollarSign}
                tone="success"
              />
              <MetricCard
                label="Meta do período"
                value={
                  summary.totals.targetCents > 0
                    ? formatMoneyCents(summary.totals.targetCents)
                    : "Sem meta"
                }
                helper="Soma das metas mensais das vendedoras"
                icon={Target}
                tone="info"
              />
              <MetricCard
                label="Atingimento"
                value={formatPercent(summary.totals.attainmentPercent)}
                helper="Sem projeção financeira"
                icon={TrendingUp}
                tone={attainmentTone(summary.totals.attainmentPercent)}
              />
              <MetricCard
                label="Vendas confirmadas"
                value={nullableCount(summary.totals.salesCount)}
                helper="Quando houver vendas registradas"
                icon={BriefcaseBusiness}
                tone="neutral"
              />
            </section>

            <GlassCard className="overflow-hidden p-0">
              <div className="flex flex-wrap items-start justify-between gap-3 border-b border-border/70 px-5 py-4 sm:px-6">
                <div>
                  <h2 className="text-lg font-semibold">Produção por vendedora</h2>
                  <p className="mt-1 text-sm text-muted-foreground">
                    Esta tela não mostra comissão, saldo nem pagamento.
                  </p>
                </div>
                <StatusBadge tone="neutral">Financeiro fora desta visão</StatusBadge>
              </div>
              {sellers.length ? (
                <div className="divide-y divide-border/60">
                  {sellers.map((seller) => (
                    <div
                      key={`${seller.teamId ?? "team"}-${seller.userId}`}
                      className="grid gap-3 px-5 py-4 md:grid-cols-[minmax(0,1fr)_auto_auto] md:items-center sm:px-6"
                    >
                      <SellerIdentity seller={seller} />
                      <p className="text-sm text-muted-foreground">
                        {seller.salesCount === null
                          ? "Quantidade aguardando contrato"
                          : `${seller.salesCount} venda(s)`}
                      </p>
                      <p className="text-base font-semibold tabular-nums">
                        {formatMoneyCents(seller.productionCents)}
                      </p>
                    </div>
                  ))}
                </div>
              ) : (
                <div className="p-5 sm:p-6">
                  <SurfaceHint
                    title="Sem produção por vendedora"
                    description="O resumo comercial não retornou produção individual para este período."
                  />
                </div>
              )}
            </GlassCard>
          </div>
        );
      }}
    </SupervisorSummaryBoundary>
  );
}

export function SupervisorResultsV11Page() {
  return (
    <SupervisorSummaryBoundary>
      {(summary) => {
        const ranked = [...summary.sellers].sort(
          (left, right) => right.productionCents - left.productionCents,
        );
        const remaining = Math.max(summary.totals.targetCents - summary.totals.actualCents, 0);
        return (
          <div className="space-y-6 pb-10">
            <SupervisorPageHeader
              title="Resultados"
              description="Meta, realizado e ritmo da equipe no período; remuneração pessoal e da empresa ficam fora desta tela."
              summary={summary}
            />

            <GlassCard className="grid gap-6 p-5 sm:p-6 xl:grid-cols-[minmax(0,1.3fr)_repeat(2,minmax(12rem,0.55fr))] xl:items-center">
              <div className="space-y-4">
                <div>
                  <p className="text-xs font-semibold uppercase tracking-[0.24em] text-primary/80">
                    Ritmo consolidado
                  </p>
                  <h2 className="mt-2 text-xl font-semibold">Progresso do período</h2>
                </div>
                <ProgressBar value={summary.totals.attainmentPercent} label="Meta da equipe" />
              </div>
              <CompactMetric
                label="Realizado"
                value={formatMoneyCents(summary.totals.actualCents)}
              />
              <CompactMetric label="Falta para a meta" value={formatMoneyCents(remaining)} />
            </GlassCard>

            <GlassCard className="overflow-hidden p-0">
              <div className="border-b border-border/70 px-5 py-4 sm:px-6">
                <h2 className="text-lg font-semibold">Composição do resultado</h2>
                <p className="mt-1 text-sm text-muted-foreground">
                  Ordenado pela produção comercial de cada vendedora da equipe.
                </p>
              </div>
              {ranked.length ? (
                <div className="divide-y divide-border/60">
                  {ranked.map((seller, index) => (
                    <div
                      key={`${seller.teamId ?? "team"}-${seller.userId}`}
                      className="grid gap-4 px-5 py-4 md:grid-cols-[auto_minmax(0,1fr)_minmax(11rem,0.45fr)_auto] md:items-center sm:px-6"
                    >
                      <div className="grid size-9 place-items-center rounded-full border border-primary/20 bg-primary/10 text-sm font-semibold text-primary">
                        {index + 1}
                      </div>
                      <SellerIdentity seller={seller} />
                      {seller.attainmentPercent !== null ? (
                        <ProgressBar value={seller.attainmentPercent} label="Atingimento" />
                      ) : (
                        <p className="text-xs text-muted-foreground">
                          Meta individual indisponível
                        </p>
                      )}
                      <p className="font-semibold tabular-nums">
                        {formatMoneyCents(seller.productionCents)}
                      </p>
                    </div>
                  ))}
                </div>
              ) : (
                <div className="p-5 sm:p-6">
                  <SurfaceHint
                    title="Sem composição individual"
                    description="Ainda não há resultados por vendedora neste período."
                  />
                </div>
              )}
            </GlassCard>
          </div>
        );
      }}
    </SupervisorSummaryBoundary>
  );
}

export function SupervisorAcademyBlockedV11Page() {
  return (
    <div className="space-y-6 pb-10">
      <PageHeader
        eyebrow="Supervisão comercial"
        title="Academy da equipe"
        description="O acompanhamento dos treinamentos da equipe ainda não está disponível para a Supervisora."
        actions={<StatusBadge tone="warning">Bloqueado por escopo</StatusBadge>}
      />
      <EmptyState
        icon={BookLock}
        title="Academy da equipe ainda indisponível"
        description="Quando for liberada, esta área mostra o progresso de cada vendedora nos cursos da Academy. Até lá, nenhum dado individual é exibido."
      />
    </div>
  );
}
