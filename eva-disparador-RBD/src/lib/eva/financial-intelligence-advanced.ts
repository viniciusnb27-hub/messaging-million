import { useMutation } from "@tanstack/react-query";
import { createRpcCaller } from "@/lib/eva/rpc";
import type {
  FinancialDecisionState,
  FinancialScenarioCode,
} from "@/lib/eva/financial-intelligence";

const rpc = createRpcCaller("eva_financial_rpc_failed");

export type ProjectedStatementMonth = {
  periodMonth: string;
  profitAndLoss: {
    revenueCents: number;
    directCostCents: number;
    taxesOnRevenueCents: number;
    delinquencyCents: number;
    gatewayCents: number;
    commissionCents: number;
    acquisitionCents: number;
    contributionMarginCents: number;
    fixedOpexCents: number;
    ebitdaCents: number;
    depreciationCents: number;
    ebitCents: number;
    interestExpenseCents: number;
    otherNonOperatingCents: number;
    incomeTaxCents: number;
    netIncomeCents: number;
  };
  cashFlow: {
    operatingCashFlowCents: number;
    capitalExpenditureCents: number;
    debtServiceCents: number;
    netCashFlowCents: number;
    endingCashCents: number;
  };
  balanceSheet: {
    cashCents: number;
    accountsReceivableCents: number;
    fixedAssetsNetCents: number;
    otherAssetsCents: number;
    totalAssetsCents: number;
    accountsPayableCents: number;
    debtCents: number;
    otherLiabilitiesCents: number;
    equityCents: number;
    totalLiabilitiesEquityCents: number;
    balanceCheckCents: number;
  };
};

export type ProjectedStatementsResponse = {
  status:
    | "READY"
    | "MODEL_NOT_READY"
    | "EBITDA_ONLY"
    | "ACCOUNTING_ASSUMPTIONS_MISSING"
    | "OPENING_BALANCE_NOT_TIED"
    | "BALANCE_OUT_OF_TOLERANCE";
  snapshotId?: string | null;
  modelId?: string;
  modelVersionId?: string;
  scenarioId?: string;
  missingAccountingDrivers?: string[];
  openingBalanceDeltaCents?: number;
  endingBalanceDeltaCents?: number;
  months?: ProjectedStatementMonth[];
  managementView?: {
    status: "EBITDA_ONLY";
    totalRevenueCents?: number;
    totalEbitdaCents?: number;
    endingCashCents?: number;
  };
  accountingView?: null;
  externalMoneyEffects: false;
};

export type CapitalAllocationCaseInput = {
  label: string;
  productKey: string | null;
  scenarioCode: FinancialScenarioCode;
  investmentCents: number;
  overrides: Record<string, number>;
};

export type CapitalAllocationResult = {
  label: string;
  productKey?: string | null;
  modelVersionId?: string;
  scenarioId?: string;
  scenarioCode?: FinancialScenarioCode;
  status:
    | "OK"
    | "MODEL_NOT_CONFIGURED"
    | "MODEL_VERSION_NOT_CONFIGURED"
    | "SCENARIO_NOT_CONFIGURED"
    | "MISSING_ASSUMPTIONS"
    | "MODEL_NOT_READY";
  decisionState?: FinancialDecisionState;
  investmentCents?: number;
  incrementalRevenueCents?: number;
  incrementalEbitdaCents?: number;
  incrementalEbitdaRoiBps?: number | null;
  paybackMonth?: number | null;
  endingCashAfterInvestmentCents?: number;
  baselineEndingCashCents?: number;
  candidateEndingCashCents?: number;
  missingDrivers?: string[];
  externalMoneyEffects: false;
};

export type CapitalAllocationResponse = {
  runId: string;
  question: string;
  mode: "DRY_RUN";
  results: CapitalAllocationResult[];
  rankingMetric: "INCREMENTAL_EBITDA_ROI_WITH_CASH_AND_PAYBACK_GUARDS";
  externalMoneyEffects: false;
  humanApprovalRequiredForCapitalAllocation: true;
};

export function useFinancialAdvancedActions(empresaId?: string | null) {
  const projectedStatements = useMutation({
    mutationFn: (payload: { modelVersionId: string; scenario: FinancialScenarioCode }) =>
      rpc<ProjectedStatementsResponse>("eva_financial_generate_projected_statements", {
        p_model_version_id: payload.modelVersionId,
        p_scenario_code: payload.scenario,
      }),
  });

  const compareCapitalAllocation = useMutation({
    mutationFn: (payload: { question: string; cases: CapitalAllocationCaseInput[] }) => {
      if (!empresaId) throw new Error("Empresa financeira não selecionada.");
      return rpc<CapitalAllocationResponse>("eva_financial_compare_capital_allocation", {
        p_empresa_id: empresaId,
        p_question: payload.question,
        p_cases: payload.cases,
      });
    },
  });

  return { projectedStatements, compareCapitalAllocation };
}
