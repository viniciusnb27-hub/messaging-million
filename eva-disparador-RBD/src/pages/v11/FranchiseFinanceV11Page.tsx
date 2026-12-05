import { ReceiptText } from "lucide-react";
import { MetricCard, PageHeader, StatusBadge } from "@/components/eva";
import { FranchiseShareBasisPendingNotice } from "@/components/eva/FranchiseShareBasisPendingNotice";
import { FranchiseShareStatementCard } from "@/components/eva/FranchiseShareStatementCard";
import { FranquiaComissaoBlocos } from "@/components/eva/FranquiaComissaoBlocos";
import { useFranquiaTelasUnificadas } from "@/hooks/useFranquiaTelasUnificadas";
import {
  V11ReadModelEmpty,
  V11ReadModelError,
  V11ReadModelLoading,
} from "@/components/eva/V11ReadModelState";
import { FranchiseBankBalanceCard } from "@/components/eva/bank/FranchiseBankBalanceCard";
import { FLAG_BANK_PAYOUTS } from "@/lib/eva/bank";
import { hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import { useAuthStore } from "@/stores/authStore";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { currentMonthRange, formatMoneyCents, formatPercent } from "@/lib/eva/v11/format";
import type { EvaFranchiseFinanceSummary } from "@/lib/eva/v11/read-models";
import { currentPeriodMonth, formatPeriodMonth } from "@/lib/eva/revenda-share-view";

export default function FranchiseFinanceV11Page() {
  const userId = useAuthStore((state) => state.user?.id);
  const empresaId = getSelectedEmpresaId(userId);
  const runtime = useEvaV11Runtime();
  const telasUnificadas = useFranquiaTelasUnificadas();
  const unitId = runtime.data?.primaryBusinessUnitId ?? null;
  const period = currentMonthRange();
  const periodMonth = currentPeriodMonth();

  const finance = useEvaV11ReadModel<EvaFranchiseFinanceSummary>({
    name: "eva_franchise_finance_summary",
    args: {
      p_empresa_id: empresaId,
      p_business_unit_id: unitId,
      p_period_start: period.start,
      p_period_end: period.end,
    },
    enabled: Boolean(empresaId && unitId),
    refetchInterval: 30_000,
  });

  if (runtime.isLoading || finance.isLoading) return <V11ReadModelLoading />;
  // A failed account lookup is not the same as "no franchise linked".
  if (runtime.isError) {
    return (
      <V11ReadModelError
        message={runtime.error instanceof Error ? runtime.error.message : undefined}
        onRetry={() => void runtime.refetch()}
      />
    );
  }
  if (!unitId) {
    return (
      <V11ReadModelEmpty description="Nenhuma unidade econômica está vinculada a este usuário. A EVA não tenta inferir uma franquia sem vínculo explícito." />
    );
  }
  if (finance.isError) {
    return (
      <V11ReadModelError
        message={finance.error instanceof Error ? finance.error.message : undefined}
        onRetry={() => void finance.refetch()}
      />
    );
  }

  const data = finance.data;
  if (!data) return null;
  const marginPercent =
    data.dre.netRevenueCents > 0
      ? (data.dre.contributionMarginCents * 100) / data.dre.netRevenueCents
      : 0;

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Franquia"
        title="Financeiro da Unidade"
        description="Recebimentos do mês, prévia da participação de 30% e extrato por pagamento. Crédito e repasse seguem pausados até a conciliação."
        meta={[{ label: "Mês", value: formatPeriodMonth(periodMonth), tone: "neutral" }]}
        actions={<StatusBadge tone="warning">Repasse pausado</StatusBadge>}
      />

      <FranchiseShareBasisPendingNotice />

      <FranchiseShareStatementCard
        empresaId={empresaId}
        businessUnitId={unitId}
        periodMonth={periodMonth}
      />

      {empresaId && hasEvaV11Flag(runtime.data, FLAG_BANK_PAYOUTS) ? (
        <FranchiseBankBalanceCard empresaId={empresaId} />
      ) : null}

      <section className="grid gap-4 md:grid-cols-2">
        <MetricCard
          label="Resultado gerencial parcial"
          value={formatMoneyCents(data.dre.managementResultCents)}
          helper={`Margem de contribuição ${formatPercent(marginPercent)}; não representa lucro líquido`}
          icon={ReceiptText}
          tone="neutral"
        />
      </section>

      {telasUnificadas.ativo ? (
        <FranquiaComissaoBlocos empresaId={empresaId} unitId={unitId} periodMonth={periodMonth} />
      ) : null}
    </div>
  );
}
