export type EvaInsightSeverity = "info" | "warning" | "critical";

export type EvaDriver = {
  key: string;
  label: string;
  impactCents: number;
  evidenceRef?: string;
};

export type EvaManagementInsight = {
  code: string;
  severity: EvaInsightSeverity;
  title: string;
  summary: string;
  impactCents?: number;
  confidence: number;
  drivers: EvaDriver[];
  recommendedActions: string[];
};

export function rankDrivers(drivers: EvaDriver[]) {
  return [...drivers].sort((a, b) => Math.abs(b.impactCents) - Math.abs(a.impactCents));
}

export function percentChange(current: number, previous: number) {
  if (previous === 0) return current === 0 ? 0 : null;
  return ((current - previous) / Math.abs(previous)) * 100;
}

export function contributionMarginPercent(
  netRevenueCents: number,
  contributionMarginCents: number,
) {
  if (netRevenueCents <= 0) return 0;
  return (contributionMarginCents / netRevenueCents) * 100;
}

export function financialHealthScore(input: {
  contributionMarginPercent: number;
  runwayMonths: number;
  delinquencyRatePercent: number;
  growthPercent: number;
  debtServiceCoverageRatio: number;
  top3CustomerConcentrationPercent: number;
  dataQualityPercent: number;
}) {
  const clamp = (value: number, min = 0, max = 100) => Math.max(min, Math.min(max, value));
  const marginScore = clamp((input.contributionMarginPercent / 35) * 100);
  const runwayScore = clamp((input.runwayMonths / 6) * 100);
  const delinquencyScore = clamp(100 - input.delinquencyRatePercent * 5);
  const growthScore = clamp(50 + input.growthPercent * 2);
  const debtScore = clamp(input.debtServiceCoverageRatio * 50);
  const concentrationScore = clamp(
    100 - Math.max(0, input.top3CustomerConcentrationPercent - 25) * 2,
  );
  const dataScore = clamp(input.dataQualityPercent);
  return Math.round(
    marginScore * 0.25 +
      runwayScore * 0.2 +
      delinquencyScore * 0.15 +
      growthScore * 0.1 +
      debtScore * 0.1 +
      concentrationScore * 0.1 +
      dataScore * 0.1,
  );
}

export function buildFinanceInsights(input: {
  current: {
    managementResultCents: number;
    contributionMarginCents: number;
    netRevenueCents: number;
    payablesOverdueCents?: number;
    debtBalanceCents?: number;
    runwayMonths?: number | null;
    delinquencyRatePercent?: number | null;
  };
  previous?: {
    managementResultCents: number;
    contributionMarginCents: number;
    netRevenueCents: number;
  };
  budget?: { managementResultCents?: number; operatingExpensesCents?: number };
  driverImpacts?: EvaDriver[];
}) {
  const insights: EvaManagementInsight[] = [];
  const drivers = rankDrivers(input.driverImpacts ?? []);
  const currentMargin = contributionMarginPercent(
    input.current.netRevenueCents,
    input.current.contributionMarginCents,
  );

  if (input.current.managementResultCents < 0) {
    insights.push({
      code: "negative_management_result",
      severity: "critical",
      title: "Resultado gerencial negativo",
      summary: "A operação fechou o recorte analisado abaixo do ponto de equilíbrio gerencial.",
      impactCents: input.current.managementResultCents,
      confidence: 1,
      drivers: drivers.slice(0, 4),
      recommendedActions: [
        "Revisar os maiores drivers negativos do período.",
        "Comparar custos diretos e despesas operacionais com orçamento.",
        "Atualizar forecast de caixa antes de assumir novos compromissos.",
      ],
    });
  }

  if ((input.current.payablesOverdueCents ?? 0) > 0) {
    insights.push({
      code: "overdue_payables",
      severity: "warning",
      title: "Existem contas vencidas",
      summary: "Há obrigações financeiras vencidas que precisam de tratamento no Exception Center.",
      impactCents: input.current.payablesOverdueCents,
      confidence: 1,
      drivers: [],
      recommendedActions: ["Priorizar títulos por materialidade, juros e criticidade operacional."],
    });
  }

  if (input.current.runwayMonths != null && input.current.runwayMonths < 2) {
    insights.push({
      code: "low_cash_runway",
      severity: input.current.runwayMonths < 1 ? "critical" : "warning",
      title: "Runway de caixa baixo",
      summary: `A cobertura estimada de caixa é de ${input.current.runwayMonths.toFixed(1)} mês(es).`,
      confidence: 0.9,
      drivers: [],
      recommendedActions: [
        "Revisar recebimentos previstos e despesas adiáveis.",
        "Simular cenário de preservação de caixa para 30/60/90 dias.",
      ],
    });
  }

  if ((input.current.delinquencyRatePercent ?? 0) >= 10) {
    insights.push({
      code: "high_delinquency",
      severity: (input.current.delinquencyRatePercent ?? 0) >= 20 ? "critical" : "warning",
      title: "Inadimplência acima do guardrail",
      summary: `A inadimplência está em ${(input.current.delinquencyRatePercent ?? 0).toFixed(1)}%.`,
      confidence: 1,
      drivers: [],
      recommendedActions: ["Priorizar cobrança e revisar concentração dos clientes inadimplentes."],
    });
  }

  if (input.previous) {
    const resultChange = percentChange(
      input.current.managementResultCents,
      input.previous.managementResultCents,
    );
    if (resultChange != null && resultChange <= -15) {
      insights.push({
        code: "result_deterioration",
        severity: resultChange <= -30 ? "critical" : "warning",
        title: "Resultado piorou versus período anterior",
        summary: `O resultado gerencial variou ${resultChange.toFixed(1)}% no período.`,
        impactCents: input.current.managementResultCents - input.previous.managementResultCents,
        confidence: 0.95,
        drivers: drivers.slice(0, 5),
        recommendedActions: [
          "Atacar os dois maiores drivers negativos antes do próximo fechamento.",
        ],
      });
    }
  }

  if (currentMargin < 15 && input.current.netRevenueCents > 0) {
    insights.push({
      code: "low_contribution_margin",
      severity: currentMargin < 5 ? "critical" : "warning",
      title: "Margem de contribuição baixa",
      summary: `A margem de contribuição está em ${currentMargin.toFixed(1)}%.`,
      confidence: 1,
      drivers: drivers.slice(0, 4),
      recommendedActions: [
        "Revisar preço, comissão, share e custos variáveis por produto/unidade.",
      ],
    });
  }

  return insights.sort((a, b) => {
    const weight: Record<EvaInsightSeverity, number> = { critical: 3, warning: 2, info: 1 };
    return weight[b.severity] - weight[a.severity];
  });
}
