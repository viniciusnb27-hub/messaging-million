import {
  AlertTriangle,
  ArrowUpRight,
  Clock3,
  MessageCircleMore,
  Target,
  UsersRound,
  WalletCards,
} from "lucide-react";
import { useQuery } from "@tanstack/react-query";
import { Link } from "react-router-dom";
import { GlassCard, MetricCard, PageHeader, StatusBadge, SurfaceHint } from "@/components/eva";
import { NovaVendaButton } from "@/components/eva/NovaVendaDialog";
import { SellerFollowupDialog } from "@/components/eva/SellerFollowupDialog";
import { SellerNewTransfersCard } from "@/components/eva/SellerNewTransfersCard";
import { sellerSaleHref } from "@/lib/eva/seller-sale";
import { fetchTeamRanking } from "@/lib/eva/seller-tools-client";
import { useFranquiaTelasUnificadas } from "@/hooks/useFranquiaTelasUnificadas";
import { metaDoVendedorCents, percentualDaMeta } from "@/lib/eva/franquia-telas";
import { QuickRepliesCard, SellerAgendaCard } from "@/components/eva/SellerToolsPanels";
import { SellerLeadTimelineDialog } from "@/components/eva/SellerLeadTimelineDialog";
import { SellerOpportunityValueDialog } from "@/components/eva/SellerOpportunityValueDialog";
import { SellerStageDialog } from "@/components/eva/SellerStageDialog";
import { V11ReadModelError, V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { Button } from "@/components/ui/button";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useAuthStore } from "@/stores/authStore";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { formatMoneyCents, formatMoneyValue, formatPercent } from "@/lib/eva/v11/format";
import {
  getSellerActionUrgency,
  type EvaSellerActionQueue,
  type EvaSellerActionUrgency,
  type EvaSellerWorkspaceSummary,
} from "@/lib/eva/v11/read-models";
import { hasEvaV11Capability, hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import { SellerBalanceCard } from "@/components/eva/bank/SellerBalanceCard";
import { FLAG_BANK_PAYOUTS } from "@/lib/eva/bank";

export default function SellerHomeV11Page() {
  const userId = useAuthStore((state) => state.user?.id);
  const empresaId = getSelectedEmpresaId(userId);
  const runtime = useEvaV11Runtime();
  const canManageFollowup = hasEvaV11Capability(runtime.data, "sales.followup.manage");
  const canManageOpportunityValue = hasEvaV11Capability(runtime.data, "sales.proposal.manage");
  const canManageStage = hasEvaV11Capability(runtime.data, "sales.pipeline.manage");
  const workspace = useEvaV11ReadModel<EvaSellerWorkspaceSummary>({
    name: "eva_seller_workspace_summary",
    args: { p_empresa_id: empresaId },
    enabled: Boolean(empresaId),
    refetchInterval: 30_000,
  });
  // Sem meta cadastrada, vale a meta padrão da franquia (R$ 5.000 por vendedor): a RPC do ranking
  // (flag eva.equipe_ranking_meta) já devolve a linha da própria pessoa; desligada, nada muda.
  const franquiaTelas = useFranquiaTelasUnificadas();
  const ranking = useQuery({
    queryKey: ["seller-home-ranking", empresaId],
    enabled: Boolean(empresaId),
    staleTime: 60_000,
    retry: false,
    queryFn: () => fetchTeamRanking(empresaId as string),
  });
  const actions = useEvaV11ReadModel<EvaSellerActionQueue>({
    name: "eva_seller_action_queue",
    args: { p_empresa_id: empresaId, p_limit: 8 },
    enabled: Boolean(empresaId && userId),
    staleTime: 15_000,
    refetchInterval: 30_000,
    queryOptions: { retry: false },
  });
  if (workspace.isLoading) return <V11ReadModelLoading />;
  if (workspace.isError) {
    return (
      <V11ReadModelError
        message={workspace.error instanceof Error ? workspace.error.message : undefined}
        onRetry={() => void workspace.refetch()}
      />
    );
  }

  const data = workspace.data;
  if (!data) return null;
  const actionQueue = actions.data;
  const myRow = ranking.data?.enabled ? ranking.data.items.find((item) => item.isMe) : undefined;
  const fallbackGoal =
    myRow || franquiaTelas.vendedor
      ? metaDoVendedorCents(
          myRow?.goalSource === "vendedor" ? myRow.goalCents : null,
          ranking.data?.defaultGoalCents,
        )
      : 0;
  const goalCents = data.quota.targetCents > 0 ? data.quota.targetCents : fallbackGoal;
  const goalActualCents =
    data.quota.targetCents > 0 ? data.quota.actualCents : (myRow?.receivedCents ?? 0);
  const goalPercent =
    data.quota.targetCents > 0
      ? data.quota.attainmentPercent
      : percentualDaMeta(goalActualCents, goalCents);

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Comercial"
        title="Meu Dia"
        description="Comece pelos leads que a IA transferiu para você. Depois, siga a fila de próximas ações. Propostas, meta e comissão ficam em Minhas vendas."
        meta={[
          {
            label: "Atualização",
            value: workspace.dataUpdatedAt
              ? new Date(workspace.dataUpdatedAt).toLocaleTimeString("pt-BR")
              : "agora",
            tone: "success",
          },
        ]}
        actions={
          <>
            <NovaVendaButton />
            <StatusBadge tone={data.queue.overdue > 0 ? "warning" : "success"}>
              {data.queue.overdue > 0 ? "Ações pendentes" : "Em dia"}
            </StatusBadge>
          </>
        }
      />

      {empresaId && userId ? <SellerNewTransfersCard sellerUserId={userId} /> : null}

      {empresaId && hasEvaV11Flag(runtime.data, FLAG_BANK_PAYOUTS) ? (
        <SellerBalanceCard empresaId={empresaId} />
      ) : null}

      <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
        <MetricCard
          label="Meta do mês"
          // Same rule as Minhas vendas: no goal (MEI, or not set yet) is "Sem meta", never "0%".
          value={goalCents > 0 && goalPercent !== null ? formatPercent(goalPercent) : "Sem meta"}
          helper={
            goalCents > 0
              ? `${formatMoneyCents(goalActualCents)} de ${formatMoneyCents(goalCents)}`
              : "Detalhes da meta e da comissão em Minhas vendas"
          }
          icon={Target}
          tone={goalCents > 0 && (goalPercent ?? 0) >= 100 ? "success" : "info"}
        />
        <Link
          to="/crm/vendas"
          className="block rounded-[1.75rem] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
        >
          <MetricCard
            label="Comissão e propostas"
            value="Minhas vendas"
            helper="Propostas enviadas, vendas pagas e comissão"
            icon={WalletCards}
            tone="success"
          />
        </Link>
        <MetricCard
          label="Oportunidades abertas"
          value={data.queue.assignedOpen}
          helper={`${formatMoneyValue(data.pipeline.openValue)} em negociação`}
          icon={UsersRound}
          tone="neutral"
        />
        <MetricCard
          label="Ações vencidas"
          value={data.queue.overdue}
          helper="Trate estas primeiro"
          icon={AlertTriangle}
          tone={data.queue.overdue > 0 ? "warning" : "success"}
        />
      </section>

      <GlassCard className="space-y-5 p-5 sm:p-6">
        <div className="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">
          <div>
            <p className="text-xs font-semibold uppercase tracking-[0.24em] text-primary/80">
              Precisa de você agora
            </p>
            <h2 className="mt-2 text-xl font-semibold text-foreground">
              Transferências da IA, clientes aguardando e compromissos
            </h2>
            <p className="mt-1 max-w-2xl text-sm leading-6 text-muted-foreground">
              Primeiro o que venceu, depois os compromissos próximos e os leads sem próxima ação.
              Para vender, use "Abrir venda" e monte a proposta: mande o link de pagamento pelo card
              do lead (ou o cliente paga pelo portal, na aba Financeiro).
            </p>
          </div>
          <StatusBadge
            tone={(actionQueue?.counts.overdue ?? data.queue.overdue) > 0 ? "warning" : "success"}
          >
            {(actionQueue?.counts.overdue ?? data.queue.overdue) > 0
              ? `${actionQueue?.counts.overdue ?? data.queue.overdue} vencida(s)`
              : "Fila em dia"}
          </StatusBadge>
        </div>

        {actions.isLoading ? (
          <div className="eva-panel-soft flex items-center gap-3 rounded-[1.15rem] p-4 text-sm text-muted-foreground">
            <Clock3 className="h-4 w-4 animate-pulse text-primary" />
            Organizando sua carteira por próxima ação…
          </div>
        ) : actions.isError ? (
          <SurfaceHint
            title="A fila detalhada ainda não está disponível"
            description="Os números do Meu Dia continuam valendo. Atualize a página em alguns minutos para ver a lista."
          />
        ) : !actionQueue || actionQueue.items.length === 0 ? (
          <SurfaceHint
            title="Fila limpa"
            description="Não há oportunidades ativas atribuídas a você neste momento. Quando o CRM receber ou atribuir novos leads, eles aparecerão aqui."
          />
        ) : (
          <div className="space-y-3">
            <div className="grid gap-3 sm:grid-cols-3">
              <QueueCount label="Agendadas" value={actionQueue.counts.scheduled} />
              <QueueCount label="Sem próxima ação" value={actionQueue.counts.unscheduled} />
              <QueueCount label="Carteira ativa" value={actionQueue.counts.assignedOpen} />
            </div>

            <div className="grid gap-2">
              {actionQueue.items.map((item) => {
                const urgency = getSellerActionUrgency(item.nextActionAt);
                const urgencyView = getUrgencyView(urgency);

                return (
                  <div
                    key={item.leadId}
                    className="eva-chip-surface grid gap-4 rounded-[1rem] p-4 lg:grid-cols-[minmax(0,1fr)_auto] lg:items-center"
                  >
                    <div className="min-w-0 space-y-2">
                      <div className="flex flex-wrap items-center gap-2">
                        <p className="truncate font-semibold text-foreground">{item.contactName}</p>
                        <StatusBadge tone={urgencyView.tone}>{urgencyView.label}</StatusBadge>
                        {item.stage.name ? (
                          <StatusBadge tone="neutral">{item.stage.name}</StatusBadge>
                        ) : null}
                      </div>
                      <div className="flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted-foreground">
                        <span>{formatNextAction(item.nextActionAt)}</span>
                        <span
                          className={
                            item.value === null ? undefined : "font-medium text-foreground"
                          }
                        >
                          {item.value === null
                            ? "Sem valor comercial"
                            : `Valor ${formatMoneyValue(item.value)}`}
                        </span>
                        {item.contactNumber ? <span>{item.contactNumber}</span> : null}
                        {!item.contactNumber && item.primaryEmail ? (
                          <span>{item.primaryEmail}</span>
                        ) : null}
                      </div>
                    </div>

                    <div className="flex flex-wrap gap-2">
                      {empresaId ? (
                        <>
                          <SellerLeadTimelineDialog empresaId={empresaId} item={item} />
                          <SellerStageDialog
                            empresaId={empresaId}
                            item={item}
                            canManage={canManageStage}
                          />
                          <SellerOpportunityValueDialog
                            empresaId={empresaId}
                            item={item}
                            canManage={canManageOpportunityValue}
                          />
                          <SellerFollowupDialog
                            empresaId={empresaId}
                            item={item}
                            canManage={canManageFollowup}
                          />
                        </>
                      ) : null}
                      {item.conversationId ? (
                        <Button asChild size="sm" variant="outline">
                          <Link to={`/inbox/${item.conversationId}`}>
                            <MessageCircleMore className="mr-2 h-4 w-4" />
                            Continuar atendimento
                          </Link>
                        </Button>
                      ) : null}
                      <Button asChild size="sm" variant="ghost">
                        <Link to={sellerSaleHref(item.leadId)}>
                          Abrir venda
                          <ArrowUpRight className="ml-2 h-4 w-4" />
                        </Link>
                      </Button>
                    </div>
                  </div>
                );
              })}
            </div>

            {actionQueue.counts.assignedOpen > actionQueue.items.length ? (
              <p className="text-xs text-muted-foreground">
                Mostrando as {actionQueue.items.length} prioridades mais urgentes de{" "}
                {actionQueue.counts.assignedOpen} oportunidades ativas.
              </p>
            ) : null}
          </div>
        )}
      </GlassCard>

      {empresaId ? (
        <>
          <SellerAgendaCard
            empresaId={empresaId}
            leads={(actionQueue?.items ?? []).map((item) => ({
              leadId: item.leadId,
              contactName: item.contactName,
            }))}
          />
          <QuickRepliesCard empresaId={empresaId} />
        </>
      ) : null}
    </div>
  );
}

function QueueCount({ label, value }: { label: string; value: number }) {
  return (
    <div className="eva-panel-soft rounded-[1.15rem] p-4">
      <p className="text-xs uppercase tracking-[0.16em] text-muted-foreground">{label}</p>
      <p className="mt-2 text-xl font-semibold text-foreground">{value}</p>
    </div>
  );
}

function getUrgencyView(urgency: EvaSellerActionUrgency): {
  label: string;
  tone: "warning" | "info" | "neutral";
} {
  if (urgency === "overdue") return { label: "Vencida", tone: "warning" };
  if (urgency === "due_soon") return { label: "Próx. 24h", tone: "info" };
  if (urgency === "scheduled") return { label: "Agendada", tone: "neutral" };
  return { label: "Sem agenda", tone: "neutral" };
}

function formatNextAction(nextActionAt: string | null) {
  if (!nextActionAt) return "Sem próxima ação definida";
  const date = new Date(nextActionAt);
  if (!Number.isFinite(date.getTime())) return "Sem próxima ação definida";
  return `Próxima ação: ${date.toLocaleString("pt-BR", {
    dateStyle: "short",
    timeStyle: "short",
  })}`;
}
