import { useEffect, useMemo, useState } from "react";
import { Activity, Save, ShieldAlert } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { GlassCard, StatusBadge } from "@/components/eva";
import { formatMoneyCents } from "@/lib/eva/v11/format";
import {
  type FinancialAssumption,
  type FinancialScenarioCode,
  useFinancialModelActions,
} from "@/lib/eva/financial-intelligence";
import { useFinancialHealthBrief } from "@/lib/eva/financial-health";

const HEALTH_GUARDRAILS: readonly {
  key: string;
  label: string;
  unit: "count" | "bps";
  display: "months" | "ratio" | "percent";
  helper: string;
}[] = [
  {
    key: "max_payback_months",
    label: "Payback máximo",
    unit: "count",
    display: "months",
    helper: "Acima deste prazo a EVA sinaliza WATCH.",
  },
  {
    key: "min_ltv_cac_ratio_bps",
    label: "LTV/CAC mínimo",
    unit: "bps",
    display: "ratio",
    helper: "Ex.: 3,0 significa LTV de pelo menos 3x o CAC.",
  },
  {
    key: "forecast_variance_alert_bps",
    label: "Alerta de desvio realizado x forecast",
    unit: "bps",
    display: "percent",
    helper: "Ex.: 10 significa alertar quando o desvio superar 10%.",
  },
] as const;

function toDisplay(value: number, display: "months" | "ratio" | "percent") {
  if (display === "ratio") return String(value / 10000);
  if (display === "percent") return String(value / 100);
  return String(value);
}

function toStored(value: string, display: "months" | "ratio" | "percent") {
  const parsed = Number(value.replace(",", "."));
  if (!Number.isFinite(parsed) || parsed < 0) return null;
  if (display === "ratio") return parsed * 10000;
  if (display === "percent") return parsed * 100;
  return parsed;
}

function toneForState(state?: string) {
  if (state === "SAFE") return "success" as const;
  if (state === "WATCH") return "warning" as const;
  if (state === "RISK" || state === "BLOCK_RECOMMENDED") return "danger" as const;
  return "info" as const;
}

export function FinancialHealthBriefPanel({
  empresaId,
  productKey,
  scenario,
  periodMonth,
  modelVersionId,
  assumptions,
}: {
  empresaId?: string | null;
  productKey: string | null;
  scenario: FinancialScenarioCode;
  periodMonth: string;
  modelVersionId: string;
  assumptions: FinancialAssumption[];
}) {
  const health = useFinancialHealthBrief({ empresaId, productKey, scenario, periodMonth });
  const actions = useFinancialModelActions({ empresaId, productKey, scenario, periodMonth });
  const [sourceRef, setSourceRef] = useState("EVA Flow / Finance");
  const [values, setValues] = useState<Record<string, string>>({});

  useEffect(() => {
    const next: Record<string, string> = {};
    for (const definition of HEALTH_GUARDRAILS) {
      const assumption = assumptions.find(
        (item) => item.driverKey === definition.key && item.periodMonth == null,
      );
      if (assumption) next[definition.key] = toDisplay(assumption.value, definition.display);
    }
    setValues(next);
  }, [assumptions]);

  const metrics = health.data?.metrics ?? {};
  const signals = health.data?.signals ?? [];
  const metricCards = useMemo(
    () => [
      {
        label: "Caixa projetado",
        value: formatMoneyCents(Number(metrics.endingCashCents ?? 0)),
      },
      {
        label: "EBITDA projetado",
        value: formatMoneyCents(Number(metrics.ebitdaCents ?? 0)),
      },
      {
        label: "Margem contribuição",
        value:
          metrics.contributionMarginBps == null
            ? "N/D"
            : `${(Number(metrics.contributionMarginBps) / 100).toLocaleString("pt-BR", {
                maximumFractionDigits: 1,
              })}%`,
      },
      {
        label: "LTV/CAC",
        value:
          metrics.ltvCacRatioBps == null
            ? "N/D"
            : `${(Number(metrics.ltvCacRatioBps) / 10000).toLocaleString("pt-BR", {
                maximumFractionDigits: 2,
              })}x`,
      },
      {
        label: "Payback",
        value:
          metrics.paybackMonths == null
            ? "N/D"
            : `${Number(metrics.paybackMonths).toLocaleString("pt-BR", {
                maximumFractionDigits: 1,
              })} meses`,
      },
      {
        label: "Runway até reserva",
        value:
          metrics.runwayMonthsToApprovedReserve == null
            ? "N/D"
            : `${Number(metrics.runwayMonthsToApprovedReserve)} meses`,
      },
    ],
    [metrics],
  );

  const save = (definition: (typeof HEALTH_GUARDRAILS)[number]) => {
    const value = toStored(values[definition.key] ?? "", definition.display);
    if (value == null) return;
    actions.upsertAssumption.mutate(
      {
        modelVersionId,
        driverKey: definition.key,
        value,
        unit: definition.unit,
        sourceRef,
        rationale: `Guardrail financeiro ${scenario} aprovado para diagnóstico executivo EVA`,
      },
      { onSuccess: () => health.refetch() },
    );
  };

  return (
    <GlassCard className="overflow-hidden p-0">
      <div className="flex flex-wrap items-start justify-between gap-4 border-b border-border/70 px-6 py-5">
        <div>
          <div className="flex items-center gap-2">
            <Activity className="size-5 text-primary" />
            <h2 className="text-lg font-semibold">Brief financeiro da EVA</h2>
          </div>
          <p className="mt-1 max-w-3xl text-sm leading-6 text-muted-foreground">
            Diagnóstico explicável contra limites aprovados. A EVA não usa um “número mágico” de
            mercado: sem guardrail versionado, a métrica permanece informativa e o alerta fica N/D.
          </p>
        </div>
        <StatusBadge tone={toneForState(health.data?.state)}>
          {health.data?.state ?? "N/D"}
        </StatusBadge>
      </div>

      <div className="grid gap-3 p-6 sm:grid-cols-2 xl:grid-cols-6">
        {metricCards.map((metric) => (
          <div key={metric.label} className="rounded-2xl border border-border/70 bg-muted/25 p-4">
            <p className="text-xs text-muted-foreground">{metric.label}</p>
            <p className="mt-2 text-lg font-semibold">{metric.value}</p>
          </div>
        ))}
      </div>

      <div className="grid gap-5 border-t border-border/70 p-6 xl:grid-cols-[minmax(0,1fr)_minmax(0,1fr)]">
        <div>
          <div className="mb-3 flex items-center gap-2">
            <ShieldAlert className="size-4 text-primary" />
            <h3 className="text-sm font-semibold">Sinais explicáveis</h3>
          </div>
          {signals.length ? (
            <div className="space-y-2">
              {signals.map((signal) => (
                <div key={signal.code} className="rounded-2xl border border-border/70 p-4">
                  <div className="flex flex-wrap items-center justify-between gap-2">
                    <p className="text-sm font-medium">{signal.code}</p>
                    <StatusBadge
                      tone={
                        signal.severity === "BLOCK" || signal.severity === "RISK"
                          ? "danger"
                          : "warning"
                      }
                    >
                      {signal.severity}
                    </StatusBadge>
                  </div>
                  <p className="mt-2 text-sm text-muted-foreground">{signal.message}</p>
                </div>
              ))}
            </div>
          ) : (
            <div className="rounded-2xl border border-dashed border-border/80 p-5 text-sm text-muted-foreground">
              Nenhum alerta disparado pelos guardrails atualmente aprovados.
            </div>
          )}
        </div>

        <div className="space-y-3">
          <Input
            value={sourceRef}
            onChange={(event) => setSourceRef(event.target.value)}
            placeholder="Fonte/decisão dos guardrails"
            aria-label="Fonte dos guardrails financeiros"
          />
          {HEALTH_GUARDRAILS.map((definition) => (
            <div
              key={definition.key}
              className="grid gap-3 rounded-2xl border border-border/70 p-4 md:grid-cols-[minmax(0,1fr)_9rem_auto] md:items-center"
            >
              <div>
                <p className="text-sm font-medium">{definition.label}</p>
                <p className="mt-1 text-xs text-muted-foreground">{definition.helper}</p>
              </div>
              <Input
                value={values[definition.key] ?? ""}
                onChange={(event) =>
                  setValues((current) => ({ ...current, [definition.key]: event.target.value }))
                }
                inputMode="decimal"
                placeholder="N/D"
                aria-label={definition.label}
              />
              <Button
                size="sm"
                variant="outline"
                onClick={() => save(definition)}
                disabled={
                  actions.upsertAssumption.isPending ||
                  toStored(values[definition.key] ?? "", definition.display) == null
                }
              >
                <Save className="mr-2 size-3.5" />
                Salvar
              </Button>
            </div>
          ))}
        </div>
      </div>
    </GlassCard>
  );
}
