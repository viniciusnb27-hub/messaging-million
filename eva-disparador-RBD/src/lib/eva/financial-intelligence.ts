import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { createRpcCaller } from "@/lib/eva/rpc";
import type { EdenFinancialContextSnapshot } from "@/lib/eden/types";

export type FinancialScenarioCode = "base" | "upside" | "downside" | "stress";
export type FinancialDriverUnit = "count" | "cents" | "bps" | "months" | "percent" | "ratio";
export type FinancialDecisionState =
  | "SAFE"
  | "WATCH"
  | "RISK"
  | "BLOCK_RECOMMENDED"
  | "HUMAN_APPROVAL_REQUIRED";

export type FinancialScenario = {
  id: string;
  code: FinancialScenarioCode;
  label: string;
  status: string;
};

export type FinancialAssumption = {
  id: string;
  driverKey: string;
  periodMonth?: string | null;
  value: number;
  unit: FinancialDriverUnit;
  sourceRef?: string | null;
  rationale?: string | null;
  confidence: string;
  status: string;
};

export type FinancialForecastMonth = {
  periodMonth: string;
  payingUnits: number;
  newUnits: number;
  churnedUnits: number;
  revenueCents: number;
  contributionMarginCents: number;
  ebitdaCents: number;
  netCashFlowCents: number;
  endingCashCents: number;
  cacCents?: number | null;
  ltvCents?: number | null;
  paybackMonths?: number | null;
  breakEvenUnits?: number | null;
  generatedAt?: string;
};

export type FinancialIntelligenceSummary = {
  readiness:
    | "MODEL_NOT_CONFIGURED"
    | "MODEL_VERSION_NOT_CONFIGURED"
    | "MISSING_ASSUMPTIONS"
    | "FORECAST_NOT_GENERATED"
    | "READY";
  empresaId: string;
  productKey?: string | null;
  periodMonth?: string;
  model?: {
    id: string;
    name: string;
    scopeType: "consolidated" | "product";
    productKey?: string | null;
  };
  modelVersion?: {
    id: string;
    version: number;
    status: string;
    baseMonth: string;
    horizonMonths: number;
    sourceSha?: string | null;
  };
  selectedScenario?: FinancialScenario;
  scenarios?: FinancialScenario[];
  missingDrivers?: string[];
  assumptions?: FinancialAssumption[];
  forecastMonths?: FinancialForecastMonth[];
  currentForecast?: Partial<FinancialForecastMonth>;
  actuals?: {
    revenueCents?: number;
    netReceiptsCents?: number;
    payablesCents?: number | null;
    payablesProductAttribution?: string;
  };
  authority?: {
    actuals: string;
    rules: string;
    planning: string;
    realEffects: string;
  };
  externalMoneyEffects?: boolean;
};

const rpc = createRpcCaller("eva_financial_rpc_failed");

export const FINANCIAL_SCOPE_OPTIONS = [
  { key: "consolidated", label: "Yatta consolidado", productKey: null },
  { key: "mobimedical", label: "MobiMedical", productKey: "mobimedical" },
  { key: "freemobi", label: "FreeMobi", productKey: "freemobi" },
  // The key stays "cardapio-digital" so saved models keep their scope; the product is MobiPedidos.
  { key: "cardapio-digital", label: "MobiPedidos", productKey: "cardapio-digital" },
] as const;

export const FINANCIAL_DRIVER_DEFINITIONS: readonly {
  key: string;
  label: string;
  unit: FinancialDriverUnit;
  helper: string;
  critical?: boolean;
}[] = [
  {
    key: "starting_paying_units",
    label: "Vidas/clientes iniciais",
    unit: "count",
    helper: "Base pagante no primeiro mês",
    critical: true,
  },
  {
    key: "new_paying_units_per_month",
    label: "Novas vidas/clientes/mês",
    unit: "count",
    helper: "Aquisição líquida antes do churn",
    critical: true,
  },
  { key: "churn_bps", label: "Churn mensal", unit: "bps", helper: "100 bps = 1%", critical: true },
  {
    key: "arpu_cents",
    label: "Receita média por unidade",
    unit: "cents",
    helper: "ARPU mensal em centavos",
    critical: true,
  },
  {
    key: "starting_cash_cents",
    label: "Caixa inicial",
    unit: "cents",
    helper: "Caixa disponível no início do horizonte",
    critical: true,
  },
  {
    key: "tax_bps",
    label: "Impostos sobre receita",
    unit: "bps",
    helper: "Alíquota gerencial aprovada",
    critical: true,
  },
  {
    key: "delinquency_bps",
    label: "Inadimplência",
    unit: "bps",
    helper: "Perda esperada de cobrança",
    critical: true,
  },
  {
    key: "gateway_bps",
    label: "Gateway/taxas",
    unit: "bps",
    helper: "Taxa variável de cobrança",
    critical: true,
  },
  {
    key: "direct_cost_bps",
    label: "Custo direto residual",
    unit: "bps",
    helper: "Custo variável percentual não capturado abaixo",
    critical: true,
  },
  {
    key: "commission_bps",
    label: "Comissão variável",
    unit: "bps",
    helper: "Percentual variável sobre receita",
    critical: true,
  },
  {
    key: "cac_cents",
    label: "CAC por nova unidade",
    unit: "cents",
    helper: "Custo incremental de aquisição",
    critical: true,
  },
  {
    key: "marketing_budget_cents",
    label: "Marketing mensal",
    unit: "cents",
    helper: "Budget fixo mensal",
    critical: true,
  },
  {
    key: "fixed_opex_cents",
    label: "OPEX fixo mensal",
    unit: "cents",
    helper: "Estrutura fixa antes de shared services",
    critical: true,
  },
  {
    key: "shared_services_allocation_cents",
    label: "Rateio Yatta",
    unit: "cents",
    helper: "Shared services alocados ao produto",
    critical: true,
  },
  {
    key: "capex_cents",
    label: "CAPEX mensal",
    unit: "cents",
    helper: "Investimentos de capital previstos",
    critical: true,
  },
  {
    key: "debt_service_cents",
    label: "Serviço da dívida",
    unit: "cents",
    helper: "Principal + juros previstos",
    critical: true,
  },
  {
    key: "working_capital_change_cents",
    label: "Variação capital de giro",
    unit: "cents",
    helper: "Consumo positivo reduz caixa",
    critical: true,
  },
  {
    key: "minimum_cash_reserve_cents",
    label: "Reserva mínima",
    unit: "cents",
    helper: "Piso de caixa para estado WATCH",
  },
  {
    key: "min_contribution_margin_bps",
    label: "Margem mínima",
    unit: "bps",
    helper: "Guardrail para decisões de preço/desconto",
  },
  {
    key: "cac_target_cents",
    label: "CAC alvo",
    unit: "cents",
    helper: "Guardrail de aquisição para agentes e campanhas",
  },
  {
    key: "max_discount_bps",
    label: "Desconto máximo",
    unit: "bps",
    helper: "Limite informativo; desconto real continua sob aprovação",
  },
  {
    key: "consultation_utilization_bps",
    label: "Utilização clínica",
    unit: "bps",
    helper: "MobiMedical: consultas esperadas por vida/mês",
  },
  {
    key: "consultation_cost_cents",
    label: "Custo por consulta",
    unit: "cents",
    helper: "MobiMedical: custo assistencial médio",
  },
  {
    key: "other_variable_cost_per_unit_cents",
    label: "Outro custo/unidade",
    unit: "cents",
    helper: "Custos variáveis unitários adicionais",
  },
  {
    key: "sales_headcount",
    label: "Headcount comercial",
    unit: "count",
    helper: "Quantidade média de vendedores",
  },
  {
    key: "seller_monthly_cost_cents",
    label: "Custo por vendedor",
    unit: "cents",
    helper: "Custo mensal completo por vendedor",
  },
] as const;

function queryKey(
  empresaId: string,
  productKey: string | null,
  scenario: FinancialScenarioCode,
  periodMonth: string,
) {
  return [
    "eva-financial-intelligence",
    empresaId,
    productKey ?? "consolidated",
    scenario,
    periodMonth,
  ] as const;
}

export async function fetchFinancialContextSnapshot(input: {
  empresaId: string;
  productKey: string | null;
  scenario: FinancialScenarioCode;
  periodMonth: string;
}) {
  return rpc<EdenFinancialContextSnapshot>("eva_financial_context_snapshot", {
    p_empresa_id: input.empresaId,
    p_product_key: input.productKey,
    p_scenario_code: input.scenario,
    p_period_month: input.periodMonth,
  });
}

export function useFinancialContextSnapshot(input: {
  empresaId?: string | null;
  productKey: string | null;
  scenario: FinancialScenarioCode;
  periodMonth: string;
}) {
  return useQuery<EdenFinancialContextSnapshot>({
    queryKey: input.empresaId
      ? [
          "eden-financial-context",
          input.empresaId,
          input.productKey ?? "consolidated",
          input.scenario,
          input.periodMonth,
        ]
      : ["eden-financial-context", "disabled"],
    enabled: Boolean(input.empresaId),
    staleTime: 15_000,
    queryFn: () =>
      fetchFinancialContextSnapshot({
        empresaId: input.empresaId!,
        productKey: input.productKey,
        scenario: input.scenario,
        periodMonth: input.periodMonth,
      }),
  });
}

export function useFinancialIntelligence(input: {
  empresaId?: string | null;
  productKey: string | null;
  scenario: FinancialScenarioCode;
  periodMonth: string;
}) {
  return useQuery<FinancialIntelligenceSummary>({
    queryKey: input.empresaId
      ? queryKey(input.empresaId, input.productKey, input.scenario, input.periodMonth)
      : ["eva-financial-intelligence", "disabled"],
    enabled: Boolean(input.empresaId),
    staleTime: 10_000,
    queryFn: () =>
      rpc<FinancialIntelligenceSummary>("eva_financial_intelligence_summary", {
        p_empresa_id: input.empresaId,
        p_product_key: input.productKey,
        p_scenario_code: input.scenario,
        p_period_month: input.periodMonth,
      }),
  });
}

export function useFinancialModelActions(input: {
  empresaId?: string | null;
  productKey: string | null;
  scenario: FinancialScenarioCode;
  periodMonth: string;
}) {
  const queryClient = useQueryClient();
  const invalidate = async () => {
    if (!input.empresaId) return;
    await Promise.all([
      queryClient.invalidateQueries({
        queryKey: ["eva-financial-intelligence", input.empresaId],
      }),
      queryClient.invalidateQueries({
        queryKey: ["eden-financial-context", input.empresaId],
      }),
    ]);
  };

  const bootstrap = useMutation({
    mutationFn: (name: string) =>
      rpc("eva_financial_bootstrap_model", {
        p_empresa_id: input.empresaId,
        p_product_key: input.productKey,
        p_name: name,
        p_base_month: input.periodMonth,
        p_horizon_months: 36,
      }),
    onSuccess: invalidate,
  });

  const upsertAssumption = useMutation({
    mutationFn: (payload: {
      modelVersionId: string;
      driverKey: string;
      value: number;
      unit: FinancialDriverUnit;
      sourceRef?: string;
      rationale?: string;
    }) =>
      rpc("eva_financial_upsert_assumption", {
        p_model_version_id: payload.modelVersionId,
        p_scenario_code: input.scenario,
        p_driver_key: payload.driverKey,
        p_value_numeric: payload.value,
        p_unit: payload.unit,
        p_source_ref: payload.sourceRef ?? null,
        p_rationale: payload.rationale ?? null,
        p_period_month: null,
      }),
    onSuccess: invalidate,
  });

  const generateForecast = useMutation({
    mutationFn: (modelVersionId: string) =>
      rpc("eva_financial_generate_forecast", {
        p_model_version_id: modelVersionId,
        p_scenario_code: input.scenario,
      }),
    onSuccess: invalidate,
  });

  const simulate = useMutation({
    mutationFn: (payload: {
      modelVersionId: string;
      question: string;
      overrides: Record<string, number>;
    }) =>
      rpc<{
        status: string;
        decisionState?: FinancialDecisionState;
        totalRevenueCents?: number;
        totalEbitdaCents?: number;
        endingCashCents?: number;
        minimumCashCents?: number;
        simulationId?: string;
        mode?: "DRY_RUN";
      }>("eva_financial_simulate", {
        p_model_version_id: payload.modelVersionId,
        p_scenario_code: input.scenario,
        p_question: payload.question,
        p_overrides: payload.overrides,
      }),
  });

  return { bootstrap, upsertAssumption, generateForecast, simulate };
}
