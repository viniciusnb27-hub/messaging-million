import { BadgeDollarSign, BriefcaseBusiness, UsersRound, WalletCards } from "lucide-react";
import { Link } from "react-router-dom";
import { GlassCard, MetricCard, PageHeader, StatusBadge, SurfaceHint } from "@/components/eva";
import { V11ReadModelError, V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useAuthStore } from "@/stores/authStore";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { currentMonthRange, formatMoneyCents, formatPercent } from "@/lib/eva/v11/format";
import { formatPeriodMonth } from "@/lib/eva/revenda-share-view";
import type {
  EvaSellerCommissionPreview,
  EvaSellerWorkspaceSummary,
} from "@/lib/eva/v11/read-models";
import { hasEvaV11Capability } from "@/lib/eva/v11/runtime";
import { isMissingCompensationPlanError } from "@/lib/eva/v11/finance-people";

export default function FinancePeopleV11Page() {
  const runtime = useEvaV11Runtime();
  const userId = useAuthStore((state) => state.user?.id);
  const context = runtime.data;
  const period = currentMonthRange();
  const seller = useEvaV11ReadModel<EvaSellerWorkspaceSummary>({
    name: "eva_seller_workspace_summary",
    args: context ? { p_empresa_id: context.empresaId } : {},
    enabled: Boolean(context && userId),
    queryOptions: { retry: false },
  });
  const preview = useEvaV11ReadModel<EvaSellerCommissionPreview>({
    name: "eva_sales_preview_seller_period",
    args:
      context && userId
        ? {
            p_empresa_id: context.empresaId,
            p_seller_user_id: userId,
            p_period_month: period.start,
          }
        : {},
    enabled: Boolean(context && userId),
    queryOptions: { retry: false },
  });

  if (runtime.isLoading || seller.isLoading || preview.isLoading) return <V11ReadModelLoading />;
  const previewFailed = preview.isError && !isMissingCompensationPlanError(preview.error);
  if (seller.isError || previewFailed) {
    const error = seller.error ?? preview.error;
    return (
      <V11ReadModelError
        message={error instanceof Error ? error.message : undefined}
        onRetry={() => {
          void seller.refetch();
          void preview.refetch();
        }}
      />
    );
  }

  const canManageCompensation = hasEvaV11Capability(context, "hr.compensation.manage");
  const earnings = seller.data?.earnings;
  const entitlement =
    preview.data?.totalEntitlementCents ?? earnings?.earnedCents ?? earnings?.entitlementCents ?? 0;

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Financeiro EVA"
        title="Pessoas e remuneração"
        description="Comissões, carteira e regras de remuneração acompanhadas no mesmo contexto operacional."
        meta={[
          { label: "Competência", value: formatPeriodMonth(period.start), tone: "info" },
          {
            label: "Acesso",
            value: canManageCompensation ? "Gestão de remuneração" : "Consulta individual",
            tone: "success",
          },
        ]}
      />

      <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
        <MetricCard
          label="Comissão elegível"
          value={formatMoneyCents(entitlement)}
          helper="Calculada somente sobre recebimentos confirmados."
          icon={BadgeDollarSign}
          tone="success"
        />
        <MetricCard
          label="Meta individual"
          value={formatPercent(seller.data?.quota.attainmentPercent)}
          helper={`${formatMoneyCents(seller.data?.quota.actualCents)} de ${formatMoneyCents(seller.data?.quota.targetCents)}`}
          icon={BriefcaseBusiness}
          tone={
            seller.data?.quota.attainmentPercent && seller.data.quota.attainmentPercent >= 100
              ? "success"
              : "info"
          }
        />
        <MetricCard
          label="Fechamento"
          value={formatMoneyCents(earnings?.closingCents)}
          helper={
            earnings?.payoutMode === "payroll"
              ? "Conforme folha configurada"
              : "Disponível no fechamento interno"
          }
          icon={WalletCards}
          tone="neutral"
        />
        <MetricCard
          label="Carteira paga"
          value={formatMoneyCents(earnings?.paidCents)}
          helper="Valores já registrados pela EVA."
          icon={UsersRound}
          tone="neutral"
        />
      </section>

      <section className="grid gap-6 xl:grid-cols-[1.2fr_0.8fr]">
        <GlassCard className="p-5 sm:p-6">
          <div className="flex flex-wrap items-start justify-between gap-4">
            <div>
              <h2 className="font-semibold">Regra aplicada à venda</h2>
              <p className="mt-1 text-sm leading-6 text-muted-foreground">
                O vínculo comercial é definido no lead e preservado quando ele vira contrato. A EVA
                usa esse histórico para o cálculo sem recalcular negócios antigos silenciosamente.
              </p>
            </div>
            <StatusBadge tone={preview.data ? "success" : "neutral"}>
              {preview.data ? `Versão ${preview.data.planVersion}` : "Sem prévia"}
            </StatusBadge>
          </div>
          {preview.data ? (
            <dl className="mt-6 grid gap-4 sm:grid-cols-2">
              <Row label="Plano de remuneração" value={preview.data.planId} />
              <Row
                label="Produção no período"
                value={formatMoneyCents(preview.data.totalProductionCents)}
              />
              <Row
                label="Faixa de comissão"
                value={formatPercent(preview.data.multiplierBps / 100)}
              />
              <Row label="Contratos elegíveis" value={String(preview.data.contracts.length)} />
            </dl>
          ) : (
            <div className="mt-6">
              <SurfaceHint
                title="Sem comissão elegível nesta competência"
                description="A prévia aparece depois de haver recebimentos confirmados e vínculo comercial válido."
              />
            </div>
          )}
        </GlassCard>

        <GlassCard className="p-5 sm:p-6">
          <h2 className="font-semibold">Administração de regras</h2>
          <p className="mt-1 text-sm leading-6 text-muted-foreground">
            RH mantém versões futuras de remuneração; regras já vinculadas a um contrato permanecem
            auditáveis.
          </p>
          <div className="mt-6 space-y-3">
            <Link
              to="/gestao/rh"
              className="flex items-center gap-3 rounded-xl border border-border/70 p-4 transition hover:border-primary/45"
            >
              <BriefcaseBusiness className="size-5 text-primary" />
              <span>
                <span className="block font-medium text-foreground">Abrir remuneração no RH</span>
                <span className="text-sm text-muted-foreground">
                  Versões, vigência e impacto para novos leads.
                </span>
              </span>
            </Link>
            <Link
              to="/crm"
              className="flex items-center gap-3 rounded-xl border border-border/70 p-4 transition hover:border-primary/45"
            >
              <UsersRound className="size-5 text-primary" />
              <span>
                <span className="block font-medium text-foreground">Vínculos comerciais</span>
                <span className="text-sm text-muted-foreground">
                  Defina vendedor responsável antes da conversão do lead.
                </span>
              </span>
            </Link>
          </div>
        </GlassCard>
      </section>
    </div>
  );
}

function Row({ label, value }: { label: string; value: string }) {
  return (
    <div className="eva-chip-surface rounded-xl p-4">
      <dt className="text-sm text-muted-foreground">{label}</dt>
      <dd className="mt-1 break-words font-semibold text-foreground">{value}</dd>
    </div>
  );
}
