import { useQuery } from "@tanstack/react-query";
import { ArrowUpRight, FileCheck2, Send, Target, WalletCards } from "lucide-react";
import { Link } from "react-router-dom";
import { GlassCard, MetricCard, PageHeader, StatusBadge, SurfaceHint } from "@/components/eva";
import { TeamRankingCard } from "@/components/eva/SellerToolsPanels";
import { V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { Button } from "@/components/ui/button";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import { FLAG_BANK_PAYOUTS } from "@/lib/eva/bank";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { formatPercent } from "@/lib/eva/v11/format";
import { hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import type { EvaSellerWorkspaceSummary } from "@/lib/eva/v11/read-models";
import { formatCents, sellerSaleHref } from "@/lib/eva/seller-sale";
import {
  listMyProposals,
  proposalStatusLabel,
  type SellerProposal,
} from "@/lib/eva/seller-proposal-client";
import {
  COMMISSION_NOT_A_SELLER,
  COMMISSION_STATUS_MESSAGES,
  INSTALLMENT_STATUS_LABELS,
  fetchSellerCommissionPreview,
  type SellerCommissionPreview,
} from "@/lib/eva/seller-commission-client";
import { fetchFranchiseCommission, fetchTeamRanking } from "@/lib/eva/seller-tools-client";
import { useFranquiaTelasUnificadas } from "@/hooks/useFranquiaTelasUnificadas";
import { metaDoVendedorCents, percentualDaMeta } from "@/lib/eva/franquia-telas";
import { useAuthStore } from "@/stores/authStore";

/**
 * "Minhas vendas": the seller's own proposals and their status, the month goal and the
 * commission. The old DB7 commission preview does not reflect the owner's rule and is not
 * shown to sellers; the franchise commission preview (eva_seller_commission_preview) is,
 * and the page shows "em breve" while that RPC is not deployed.
 */
/** Só a regra do tipo de contrato da própria pessoa (a regra dos 200% saiu). */
function commissionRuleText(contractType: "CLT" | "MEI" | null) {
  if (contractType === "MEI") return " Você recebe comissão sobre todas as vendas pagas.";
  if (contractType === "CLT") {
    return " Você tem salário mais comissão sobre o que passar da meta de R$ 5.000.";
  }
  return "";
}

export default function SellerSalesV11Page() {
  const userId = useAuthStore((state) => state.user?.id);
  const selectedEmpresaId = getSelectedEmpresaId(userId);
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId ?? selectedEmpresaId;
  const payer = hasEvaV11Flag(runtime.data, FLAG_BANK_PAYOUTS) ? "a Yatta" : "a sua franquia";
  // Meu Dia only exists for the seller surface; the owner works from the Pipeline.
  const isSeller = (runtime.data?.roles ?? []).includes("seller");
  const workspace = useEvaV11ReadModel<EvaSellerWorkspaceSummary>({
    name: "eva_seller_workspace_summary",
    args: { p_empresa_id: empresaId },
    enabled: Boolean(empresaId),
    staleTime: 30_000,
    queryOptions: { retry: false },
  });
  const proposals = useQuery({
    queryKey: ["seller-my-proposals", empresaId, userId],
    enabled: Boolean(empresaId && userId),
    refetchInterval: 30_000,
    queryFn: () => listMyProposals(empresaId!),
  });
  const commission = useQuery({
    queryKey: ["seller-commission-preview", empresaId, userId],
    enabled: Boolean(empresaId && userId),
    staleTime: 60_000,
    retry: false,
    queryFn: () => fetchSellerCommissionPreview(empresaId!),
  });

  // Franchise commission rule (F8): shown simply when its flag is on; otherwise the preview above stays.
  const franchiseCommission = useQuery({
    queryKey: ["seller-franchise-commission", empresaId, userId],
    enabled: Boolean(empresaId && userId),
    staleTime: 60_000,
    retry: false,
    queryFn: () => fetchFranchiseCommission(empresaId!),
  });

  // Sem meta cadastrada vale a meta padrão da franquia (R$ 5.000), a mesma do Meu Dia.
  const franquiaTelas = useFranquiaTelasUnificadas();
  const ranking = useQuery({
    queryKey: ["seller-sales-ranking", empresaId],
    enabled: Boolean(empresaId),
    staleTime: 60_000,
    retry: false,
    queryFn: () => fetchTeamRanking(empresaId!),
  });

  if (runtime.isLoading || (proposals.isLoading && Boolean(empresaId))) {
    return <V11ReadModelLoading />;
  }

  const quota = workspace.data?.quota ?? null;
  const notASeller = commission.data === COMMISSION_NOT_A_SELLER;
  const preview =
    commission.data && commission.data !== COMMISSION_NOT_A_SELLER ? commission.data : null;
  // A seller outside a franchise gets a preview with no goal; the goal then comes
  // from the company quota instead of showing "Sem meta".
  const goalPreview = preview && preview.status !== "not_franchise_seller" ? preview : null;
  const baseGoalCents = goalPreview
    ? goalPreview.goalCents
    : quota && quota.targetCents > 0
      ? quota.targetCents
      : null;
  const myRow = ranking.data?.enabled ? ranking.data.items.find((item) => item.isMe) : undefined;
  const usingDefaultGoal = !baseGoalCents && (Boolean(myRow) || franquiaTelas.vendedor);
  const goalCents = usingDefaultGoal
    ? metaDoVendedorCents(
        myRow?.goalSource === "vendedor" ? myRow.goalCents : null,
        ranking.data?.defaultGoalCents,
      )
    : baseGoalCents;
  const goalActualCents = usingDefaultGoal
    ? (myRow?.receivedCents ?? quota?.actualCents ?? 0)
    : goalPreview
      ? goalPreview.productionCents
      : (quota?.actualCents ?? 0);
  // The real percentage can pass 100 (a CLT seller above the goal); it is shown as is.
  // The franchise preview sends null for MEI sellers, so it is derived when a goal exists.
  const goalPercent = usingDefaultGoal
    ? percentualDaMeta(goalActualCents, goalCents ?? 0)
    : goalPreview
      ? (goalPreview.goalProgressPercent ??
        (goalCents ? Math.round((goalActualCents / goalCents) * 1000) / 10 : null))
      : (quota?.attainmentPercent ?? null);
  const isMei = preview?.contractType === "MEI";
  const items = proposals.data ?? [];
  const waiting = items.filter((item) => item.status === "SENT" || item.status === "ACCEPTED");
  const confirmed = items.filter((item) => item.status === "CONFIRMED");
  const confirmedMonthly = confirmed.reduce((sum, item) => sum + item.monthlyAmountCents, 0);

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Comercial"
        title="Minhas vendas"
        description="Suas propostas, o que já foi pago e a sua meta. Só você vê estes números."
      />

      <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
        <MetricCard
          label="Meta do mês"
          value={goalCents && goalPercent !== null ? formatPercent(goalPercent) : "Sem meta"}
          helper={
            goalCents
              ? `${formatCents(goalActualCents)} de ${formatCents(goalCents)}`
              : isMei
                ? "MEI recebe comissão em todas as vendas pagas"
                : "O gestor ainda não definiu sua meta"
          }
          icon={Target}
          tone={goalPercent !== null && goalPercent >= 100 ? "success" : "info"}
        />
        <MetricCard
          label="Aguardando o cliente"
          value={waiting.length}
          helper="Propostas enviadas ou aceitas, ainda sem pagamento"
          icon={Send}
          tone="neutral"
        />
        <MetricCard
          label="Vendas pagas / ativas"
          value={confirmed.length}
          helper={`${formatCents(confirmedMonthly)} por mês em planos ativos`}
          icon={FileCheck2}
          tone="success"
        />
        <MetricCard
          label="Comissão a receber no mês"
          value={
            franchiseCommission.data
              ? formatCents(franchiseCommission.data.comissaoDoMesCents)
              : preview
                ? formatCents(preview.commissionDueCents)
                : notASeller
                  ? "Não se aplica"
                  : commission.isLoading
                    ? "Calculando…"
                    : commission.isError
                      ? "Indisponível"
                      : "Em breve"
          }
          helper={
            franchiseCommission.data
              ? `${formatCents(franchiseCommission.data.comissaoPrevistaCents)} previstos nos próximos meses. Quem paga é ${payer}.`
              : preview
                ? `${formatCents(preview.upcomingCents)} nos próximos meses`
                : notASeller
                  ? "A comissão aparece para quem vende pela franquia"
                  : commission.isError
                    ? "Não foi possível calcular agora. Atualize a página em alguns instantes."
                    : commission.isLoading
                      ? "Buscando a prévia da sua comissão"
                      : "A prévia da comissão aparece aqui"
          }
          icon={WalletCards}
          tone={preview || franchiseCommission.data ? "success" : "neutral"}
        />
      </section>

      {empresaId ? <TeamRankingCard empresaId={empresaId} /> : null}

      {preview ? <CommissionDetail preview={preview} payer={payer} /> : null}

      <SurfaceHint
        title="Como a comissão funciona"
        description={`Você ganha o valor de uma mensalidade do plano vendido, pago em 3 parcelas mensais, só para vendas pagas. Cancelamento em até 3 meses cancela as parcelas que faltam.${commissionRuleText(preview?.contractType ?? null)} Quem paga é ${payer}.`}
      />

      {proposals.isError ? (
        <SurfaceHint
          title="Não foi possível carregar suas propostas"
          description="Atualize a página em alguns instantes. Seus leads e conversas continuam funcionando."
        />
      ) : items.length === 0 ? (
        <SurfaceHint
          title="Nenhuma proposta ainda"
          description={`Abra um lead em ${isSeller ? "Meu Dia" : "Pipeline"} e use "Abrir venda" para montar a proposta. Mande o link de pagamento pelo card do lead (ou o cliente paga pelo portal, na aba Financeiro).`}
        />
      ) : (
        <GlassCard className="overflow-hidden p-0">
          <div className="border-b border-border/70 px-5 py-4">
            <h2 className="font-semibold">Suas propostas</h2>
            <p className="mt-1 text-sm text-muted-foreground">
              Enviada → aceita → paga / ativa. Atualiza sozinho.
            </p>
          </div>
          <div className="divide-y divide-border/70">
            {items.map((item) => (
              <ProposalRow key={item.proposalId} proposal={item} />
            ))}
          </div>
        </GlassCard>
      )}

      <div className="flex flex-wrap gap-3">
        <Button asChild>
          <Link to={isSeller ? "/crm/meu-dia" : "/crm"}>
            {isSeller ? "Ir para Meu Dia" : "Ir para o Pipeline"}
            <ArrowUpRight className="ml-2 size-4" />
          </Link>
        </Button>
      </div>
    </div>
  );
}

function CommissionDetail({ preview, payer }: { preview: SellerCommissionPreview; payer: string }) {
  // Only due/scheduled/cancelled arrive in practice: a CLT sale below the goal has no
  // installment, and the reason is the top-level status.
  const visible = preview.installments;
  return (
    <GlassCard className="space-y-4 p-5 sm:p-6">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h2 className="font-semibold">Comissão</h2>
        <StatusBadge tone="info">
          {preview.contractType ? `Vendedor ${preview.contractType}` : "Tipo de contrato pendente"}
          {preview.revendaName ? ` · ${preview.revendaName}` : ""}
        </StatusBadge>
      </div>
      {preview.status !== "ok" ? (
        <SurfaceHint
          title="Falta um cadastro"
          description={COMMISSION_STATUS_MESSAGES[preview.status]}
        />
      ) : null}
      <div className="grid gap-3 sm:grid-cols-3">
        <div className="eva-panel-soft rounded-[1.15rem] p-4">
          <p className="text-xs text-muted-foreground">A receber neste mês</p>
          <p className="mt-1 text-xl font-semibold">{formatCents(preview.commissionDueCents)}</p>
        </div>
        <div className="eva-panel-soft rounded-[1.15rem] p-4">
          <p className="text-xs text-muted-foreground">Próximos meses</p>
          <p className="mt-1 text-xl font-semibold">{formatCents(preview.upcomingCents)}</p>
        </div>
        <div className="eva-panel-soft rounded-[1.15rem] p-4">
          <p className="text-xs text-muted-foreground">Cancelado</p>
          <p className="mt-1 text-xl font-semibold">{formatCents(preview.cancelledCents)}</p>
        </div>
      </div>
      {visible.length === 0 ? (
        <p className="text-sm text-muted-foreground">
          Nenhuma parcela de comissão ainda. Ela começa no mês do primeiro pagamento do cliente.
        </p>
      ) : (
        <div className="divide-y divide-border/70 rounded-[1rem] border">
          {visible.map((item) => (
            <div
              key={`${item.contractId}:${item.installmentNumber}`}
              className="flex flex-wrap items-center justify-between gap-2 px-4 py-3 text-sm"
            >
              <span>
                {item.contractNumber ?? "Venda"} · parcela {item.installmentNumber} de{" "}
                {item.installmentCount} · {formatMonth(item.dueMonth)}
              </span>
              <span className="flex items-center gap-2">
                <span className="font-medium">{formatCents(item.amountCents)}</span>
                <StatusBadge
                  tone={
                    item.status === "due"
                      ? "success"
                      : item.status === "scheduled"
                        ? "info"
                        : "neutral"
                  }
                >
                  {INSTALLMENT_STATUS_LABELS[item.status]}
                </StatusBadge>
              </span>
            </div>
          ))}
        </div>
      )}
      <p className="text-xs text-muted-foreground">
        Prévia. O valor final sai no fechamento do mês e quem paga é {payer}.
      </p>
    </GlassCard>
  );
}

function formatMonth(month: string) {
  const date = new Date(`${month.slice(0, 7)}-01T12:00:00`);
  return Number.isFinite(date.getTime())
    ? date.toLocaleDateString("pt-BR", { month: "long", year: "numeric" })
    : month;
}

function ProposalRow({ proposal }: { proposal: SellerProposal }) {
  return (
    <div className="grid gap-2 px-5 py-4 sm:grid-cols-[minmax(0,1fr)_auto_auto] sm:items-center">
      <div className="min-w-0">
        <p className="truncate font-medium">
          {proposal.contactName ?? "Cliente"}
          {proposal.customerKind === "COMPANY" && proposal.companyLegalName
            ? ` · ${proposal.companyLegalName}`
            : ""}
        </p>
        <p className="text-xs text-muted-foreground">
          {proposal.customerKind === "COMPANY" ? `${proposal.lives} vidas` : "Pessoa física"} ·{" "}
          {formatCents(proposal.monthlyAmountCents)}/mês ·{" "}
          {proposal.billingMode === "POSTPAID" ? "fatura mensal" : "PIX"}
        </p>
      </div>
      <StatusBadge
        tone={
          proposal.status === "CONFIRMED"
            ? "success"
            : proposal.status === "CANCELLED" || proposal.status === "EXPIRED"
              ? "neutral"
              : "info"
        }
      >
        {proposalStatusLabel(proposal)}
      </StatusBadge>
      <Button asChild size="sm" variant="ghost">
        <Link to={sellerSaleHref(proposal.leadId)}>
          Abrir venda
          <ArrowUpRight className="ml-2 h-4 w-4" />
        </Link>
      </Button>
    </div>
  );
}

export function isSellerCommissionSetupError(message?: string) {
  const normalized = message?.toLocaleLowerCase("pt-BR") ?? "";
  return (
    normalized.includes("plano de compensacao") ||
    normalized.includes("plano de compensação") ||
    normalized.includes("seller profile") ||
    normalized.includes("perfil de vendedor")
  );
}
