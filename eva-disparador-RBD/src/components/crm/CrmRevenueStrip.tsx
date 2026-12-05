import { CircleDollarSign, Hourglass, TrendingUp, Trophy } from "lucide-react";
import { Skeleton } from "@/components/ui/skeleton";
import {
  centsToBRL,
  conversionByStage,
  formatDays,
  moneyBRL,
  overallConversion,
  type FunnelSummary,
} from "@/lib/eva/crm-receita";

type Tile = {
  id: string;
  label: string;
  value: string;
  helper: string;
  icon: typeof CircleDollarSign;
};

/** Topo do CRM: a receita em negociação, o ganho do mês, a conversão e o tempo até a venda. */
export function CrmRevenueStrip({
  summary,
  loading,
  monthSales,
}: {
  summary: FunnelSummary;
  loading: boolean;
  /** Mesmo número do Cockpit (eva_cockpit_snapshot). null = não disponível para este perfil. */
  monthSales: { cents: number; count: number } | null;
}) {
  const conversion = overallConversion(summary);
  const steps = conversionByStage(summary);
  const mine = summary.scope === "CARTEIRA";
  const tiles: Tile[] = [
    {
      id: "negociacao",
      label: mine ? "Em negociação (minha carteira)" : "Em negociação",
      value: moneyBRL.format(summary.negotiation.value),
      helper: `${summary.negotiation.leads} ${summary.negotiation.leads === 1 ? "contato" : "contatos"} nas etapas de venda`,
      icon: CircleDollarSign,
    },
    ...(monthSales
      ? [
          {
            id: "ganho",
            label: "Ganho no mês",
            value: centsToBRL(monthSales.cents),
            helper: `${monthSales.count} ${monthSales.count === 1 ? "venda" : "vendas"} pagas`,
            icon: Trophy,
          },
        ]
      : []),
    {
      id: "conversao",
      label: "Conversão em cliente",
      value: conversion === null ? "—" : `${conversion}%`,
      helper:
        summary.cohort > 0
          ? `de ${summary.cohort} ${summary.cohort === 1 ? "contato trabalhado" : "contatos trabalhados"}`
          : "Ainda sem contatos trabalhados",
      icon: TrendingUp,
    },
    {
      id: "tempo",
      label: "Tempo médio até a venda",
      value: formatDays(summary.daysToSale),
      helper:
        summary.saleSample > 0
          ? `média de ${summary.saleSample} ${summary.saleSample === 1 ? "venda" : "vendas"}`
          : "Ainda sem vendas para medir",
      icon: Hourglass,
    },
  ];
  return (
    <section aria-label="Receita do funil" className="space-y-3" data-testid="crm-receita">
      <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        {tiles.map(({ id, label, value, helper, icon: Icon }) => (
          <div
            key={id}
            data-testid={`crm-kpi-${id}`}
            className="min-w-0 rounded-xl border bg-card p-3 sm:p-4"
          >
            <div className="flex items-center gap-2 text-xs font-medium text-muted-foreground">
              <Icon className="h-4 w-4 shrink-0 text-primary" aria-hidden="true" />
              <span className="truncate">{label}</span>
            </div>
            {loading ? (
              <Skeleton className="mt-2 h-7 w-24" />
            ) : (
              <p className="mt-1.5 truncate text-xl font-semibold tracking-tight sm:text-2xl">
                {value}
              </p>
            )}
            <p className="mt-0.5 truncate text-xs text-muted-foreground">{helper}</p>
          </div>
        ))}
      </div>
      {steps.length > 0 ? (
        <div
          className="flex items-center gap-2 overflow-x-auto rounded-xl border bg-card px-3 py-2 text-xs"
          data-testid="crm-conversao-etapas"
        >
          <span className="shrink-0 font-medium text-muted-foreground">Chegaram até:</span>
          {steps.map((step) => (
            <span
              key={step.key}
              className="shrink-0 rounded-full bg-muted px-2.5 py-1"
              title={`${step.count} de ${summary.cohort} contatos trabalhados`}
            >
              {step.label} <strong className="font-semibold">{step.percent}%</strong>
            </span>
          ))}
        </div>
      ) : null}
    </section>
  );
}
