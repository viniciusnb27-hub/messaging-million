import { BadgeDollarSign, ChartNoAxesCombined, ReceiptText, WalletCards } from "lucide-react";
import { MetricCard, PageHeader, StatusBadge } from "@/components/eva";
import { FranchiseShareBasisPendingNotice } from "@/components/eva/FranchiseShareBasisPendingNotice";
import { V11ReadModelError, V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { lazy, Suspense } from "react";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { hasEvaV11Capability } from "@/lib/eva/v11/runtime";
import { useAuthStore } from "@/stores/authStore";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import {
  currentMonthRange,
  formatMoneyCents,
  formatPercent,
  formatPeriodBR,
} from "@/lib/eva/v11/format";
import type { EvaManagementDre } from "@/lib/eva/v11/read-models";

function DreCorpo() {
  const userId = useAuthStore((state) => state.user?.id);
  const empresaId = getSelectedEmpresaId(userId);
  const period = currentMonthRange();
  const dre = useEvaV11ReadModel<EvaManagementDre>({
    name: "eva_management_dre",
    args: {
      p_empresa_id: empresaId,
      p_period_start: period.start,
      p_period_end: period.end,
      p_business_unit_id: null,
    },
    enabled: Boolean(empresaId),
    refetchInterval: 30_000,
  });

  if (dre.isLoading) return <V11ReadModelLoading />;
  if (dre.isError) {
    return (
      <V11ReadModelError
        message={dre.error instanceof Error ? dre.error.message : undefined}
        onRetry={() => void dre.refetch()}
      />
    );
  }

  const data = dre.data;
  if (!data) return null;
  const marginPercent =
    data.netRevenueCents > 0 ? (data.contributionMarginCents * 100) / data.netRevenueCents : 0;

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Financeiro"
        title="DRE Gerencial"
        description="Resultado gerencial por competência, separado do fluxo de caixa; ainda não representa lucro líquido."
        meta={[
          { label: "Período", value: formatPeriodBR(period.start, period.end), tone: "info" },
          {
            label: "Atualizado",
            value: dre.dataUpdatedAt
              ? new Date(dre.dataUpdatedAt).toLocaleTimeString("pt-BR")
              : "agora",
            tone: "success",
          },
        ]}
        actions={<StatusBadge tone="warning">Share de franquia pendente</StatusBadge>}
      />

      <FranchiseShareBasisPendingNotice />

      <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
        <MetricCard
          label="Receita líquida"
          value={formatMoneyCents(data.netRevenueCents)}
          helper={`Bruta ${formatMoneyCents(data.grossRevenueCents)}`}
          icon={BadgeDollarSign}
          tone="info"
        />
        <MetricCard
          label="Margem de contribuição"
          value={formatMoneyCents(data.contributionMarginCents)}
          helper={`${formatPercent(marginPercent)} da receita líquida`}
          icon={ChartNoAxesCombined}
          tone="neutral"
        />
        <MetricCard
          label="EBITDA gerencial"
          value={formatMoneyCents(data.managementEbitdaCents)}
          helper={`Opex ${formatMoneyCents(data.operatingExpensesCents)}`}
          icon={ReceiptText}
          tone="neutral"
        />
        <MetricCard
          label="Resultado gerencial parcial"
          value={formatMoneyCents(data.managementResultCents)}
          helper={`Financeiro ${formatMoneyCents(data.financialResultCents)}`}
          icon={WalletCards}
          tone="neutral"
        />
      </section>
    </div>
  );
}

const ExecutiveBiV11Page = lazy(() => import("@/pages/v11/ExecutiveBiV11Page"));

/** DRE com o BI executivo no fim (antes /gestao/bi): o bloco só existe com bi.executive.read. */
export default function DreV11Page() {
  const runtime = useEvaV11Runtime();
  const mostrarBi = hasEvaV11Capability(runtime.data, "bi.executive.read");

  return (
    <div className="space-y-6">
      <DreCorpo />
      {mostrarBi ? (
        <section
          aria-label="BI executivo"
          className="space-y-6 border-t border-border/70 pt-6 pb-8"
        >
          <Suspense fallback={null}>
            <ExecutiveBiV11Page embedded />
          </Suspense>
        </section>
      ) : null}
    </div>
  );
}
