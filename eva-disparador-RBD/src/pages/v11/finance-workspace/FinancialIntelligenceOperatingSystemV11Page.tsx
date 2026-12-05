import { useSearchParams } from "react-router-dom";
import { FinancialCapitalAllocationPanel } from "@/components/eva/FinancialCapitalAllocationPanel";
import { FinancialHealthBriefPanel } from "@/components/eva/FinancialHealthBriefPanel";
import { FinancialStatementsPanel } from "@/components/eva/FinancialStatementsPanel";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { currentMonthRange } from "@/lib/eva/v11/format";
import {
  FINANCIAL_SCOPE_OPTIONS,
  type FinancialScenarioCode,
  useFinancialIntelligence,
} from "@/lib/eva/financial-intelligence";
import FinancialIntelligenceV11Page from "@/pages/v11/finance-workspace/FinancialIntelligenceV11Page";

export default function FinancialIntelligenceOperatingSystemV11Page() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId;
  const period = currentMonthRange();
  const [params] = useSearchParams();
  const scopeKey = params.get("scope") ?? "consolidated";
  const scope =
    FINANCIAL_SCOPE_OPTIONS.find((item) => item.key === scopeKey) ?? FINANCIAL_SCOPE_OPTIONS[0];
  const scenario = (params.get("scenario") as FinancialScenarioCode | null) ?? "base";

  const intelligence = useFinancialIntelligence({
    empresaId,
    productKey: scope.productKey,
    scenario,
    periodMonth: period.start,
  });

  return (
    <div className="space-y-6">
      <FinancialIntelligenceV11Page />

      {intelligence.data?.modelVersion?.id ? (
        <FinancialHealthBriefPanel
          empresaId={empresaId}
          productKey={scope.productKey}
          periodMonth={period.start}
          scenario={scenario}
          modelVersionId={intelligence.data.modelVersion.id}
          assumptions={intelligence.data.assumptions ?? []}
        />
      ) : null}

      {intelligence.data?.modelVersion?.id ? (
        <FinancialStatementsPanel
          empresaId={empresaId}
          productKey={scope.productKey}
          periodMonth={period.start}
          scenario={scenario}
          modelVersionId={intelligence.data.modelVersion.id}
          assumptions={intelligence.data.assumptions ?? []}
        />
      ) : null}

      <FinancialCapitalAllocationPanel empresaId={empresaId} scenario={scenario} />
    </div>
  );
}
