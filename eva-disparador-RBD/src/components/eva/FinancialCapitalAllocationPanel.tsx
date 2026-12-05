import { useMemo, useState } from "react";
import { Landmark, Play, TrendingUp } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { GlassCard, StatusBadge } from "@/components/eva";
import { formatMoneyCents } from "@/lib/eva/v11/format";
import {
  FINANCIAL_SCOPE_OPTIONS,
  type FinancialDecisionState,
  type FinancialScenarioCode,
} from "@/lib/eva/financial-intelligence";
import {
  type CapitalAllocationCaseInput,
  useFinancialAdvancedActions,
} from "@/lib/eva/financial-intelligence-advanced";
import { describeError } from "@/lib/eva/conversation-errors";

type CapitalDraft = Record<
  string,
  {
    investmentReais: string;
    expectedNewUnitsPerMonth: string;
  }
>;

function decisionTone(state?: FinancialDecisionState) {
  if (state === "SAFE") return "success" as const;
  if (state === "WATCH") return "warning" as const;
  if (state === "RISK" || state === "BLOCK_RECOMMENDED") return "danger" as const;
  return "info" as const;
}

function parseDecimal(value: string) {
  const parsed = Number(value.replace(",", ".").trim());
  return Number.isFinite(parsed) ? parsed : null;
}

export function FinancialCapitalAllocationPanel({
  empresaId,
  scenario,
}: {
  empresaId?: string | null;
  scenario: FinancialScenarioCode;
}) {
  const advanced = useFinancialAdvancedActions(empresaId);
  const [question, setQuestion] = useState(
    "Onde este capital tende a gerar melhor retorno sem pressionar o caixa?",
  );
  const [drafts, setDrafts] = useState<CapitalDraft>(() =>
    Object.fromEntries(
      FINANCIAL_SCOPE_OPTIONS.map((scope) => [
        scope.key,
        { investmentReais: "", expectedNewUnitsPerMonth: "" },
      ]),
    ),
  );

  const cases = useMemo<CapitalAllocationCaseInput[]>(() => {
    const output: CapitalAllocationCaseInput[] = [];
    for (const scope of FINANCIAL_SCOPE_OPTIONS) {
      const draft = drafts[scope.key];
      const investment = parseDecimal(draft?.investmentReais ?? "");
      const expectedUnits = parseDecimal(draft?.expectedNewUnitsPerMonth ?? "");
      if (investment == null || investment <= 0 || expectedUnits == null) continue;
      output.push({
        label: scope.label,
        productKey: scope.productKey,
        scenarioCode: scenario,
        investmentCents: Math.round(investment * 100),
        overrides: { new_paying_units_per_month: expectedUnits },
      });
    }
    return output;
  }, [drafts, scenario]);

  const rankedResults = useMemo(() => {
    const results = [...(advanced.compareCapitalAllocation.data?.results ?? [])];
    return results.sort((a, b) => {
      const stateRank = (state?: FinancialDecisionState) => {
        if (state === "SAFE") return 0;
        if (state === "WATCH") return 1;
        if (state === "RISK") return 2;
        if (state === "BLOCK_RECOMMENDED") return 3;
        return 4;
      };
      const stateDelta = stateRank(a.decisionState) - stateRank(b.decisionState);
      if (stateDelta !== 0) return stateDelta;
      return (b.incrementalEbitdaRoiBps ?? -Infinity) - (a.incrementalEbitdaRoiBps ?? -Infinity);
    });
  }, [advanced.compareCapitalAllocation.data]);

  return (
    <GlassCard className="overflow-hidden p-0">
      <div className="flex flex-wrap items-start justify-between gap-4 border-b border-border/70 px-6 py-5">
        <div>
          <div className="flex items-center gap-2">
            <Landmark className="size-5 text-primary" />
            <h2 className="text-lg font-semibold">Alocação de capital</h2>
          </div>
          <p className="mt-1 max-w-3xl text-sm leading-6 text-muted-foreground">
            Compare onde investir usando o efeito operacional que a diretoria acredita conseguir em
            cada produto. A EVA mede retorno incremental, caixa e payback; não movimenta nenhum
            valor.
          </p>
        </div>
        <StatusBadge tone="info">DRY_RUN</StatusBadge>
      </div>

      <div className="space-y-4 p-6">
        <Input
          value={question}
          onChange={(event) => setQuestion(event.target.value)}
          placeholder="Pergunta de alocação de capital"
          aria-label="Pergunta de alocação de capital"
        />

        <div className="overflow-x-auto rounded-2xl border border-border/70">
          <table className="w-full min-w-[720px] text-sm">
            <thead className="bg-muted/35 text-left text-xs uppercase tracking-wide text-muted-foreground">
              <tr>
                <th className="px-4 py-3">Escopo</th>
                <th className="px-4 py-3">Capital a investir (R$)</th>
                <th className="px-4 py-3">Unidades pagantes/mês após investimento</th>
              </tr>
            </thead>
            <tbody className="divide-y divide-border/60">
              {FINANCIAL_SCOPE_OPTIONS.map((scope) => (
                <tr key={scope.key}>
                  <td className="px-4 py-3 font-medium">{scope.label}</td>
                  <td className="px-4 py-3">
                    <Input
                      value={drafts[scope.key]?.investmentReais ?? ""}
                      onChange={(event) =>
                        setDrafts((current) => ({
                          ...current,
                          [scope.key]: {
                            ...current[scope.key],
                            investmentReais: event.target.value,
                          },
                        }))
                      }
                      inputMode="decimal"
                      placeholder="0,00"
                      aria-label={`Capital para ${scope.label}`}
                    />
                  </td>
                  <td className="px-4 py-3">
                    <Input
                      value={drafts[scope.key]?.expectedNewUnitsPerMonth ?? ""}
                      onChange={(event) =>
                        setDrafts((current) => ({
                          ...current,
                          [scope.key]: {
                            ...current[scope.key],
                            expectedNewUnitsPerMonth: event.target.value,
                          },
                        }))
                      }
                      inputMode="decimal"
                      placeholder="0"
                      aria-label={`Unidades mensais para ${scope.label}`}
                    />
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>

        <div className="flex flex-wrap items-center justify-between gap-3">
          <p className="text-xs text-muted-foreground">
            Para comparar, cada caso precisa de modelo configurado, premissas críticas aprovadas e
            uma expectativa explícita de ganho operacional. A EVA não inventa essa expectativa.
          </p>
          <Button
            onClick={() => advanced.compareCapitalAllocation.mutate({ question, cases })}
            disabled={advanced.compareCapitalAllocation.isPending || cases.length === 0}
          >
            <Play className="mr-2 size-4" />
            Comparar capital
          </Button>
        </div>

        {advanced.compareCapitalAllocation.error ? (
          <p className="text-sm text-destructive">
            {describeError(
              advanced.compareCapitalAllocation.error,
              "Falha ao comparar alocação de capital.",
            )}
          </p>
        ) : null}

        {rankedResults.length ? (
          <div className="grid gap-3 lg:grid-cols-2 xl:grid-cols-4">
            {rankedResults.map((result, index) => (
              <div
                key={`${result.label}-${index}`}
                className="rounded-2xl border border-border/70 bg-muted/25 p-4"
              >
                <div className="flex items-start justify-between gap-2">
                  <div>
                    <p className="text-xs text-muted-foreground">
                      #{index + 1} · {result.label}
                    </p>
                    <p className="mt-1 font-semibold">{result.status}</p>
                  </div>
                  {result.decisionState ? (
                    <StatusBadge tone={decisionTone(result.decisionState)}>
                      {result.decisionState}
                    </StatusBadge>
                  ) : null}
                </div>
                {result.status === "OK" ? (
                  <div className="mt-4 space-y-2 text-sm">
                    <p>
                      Capital: <strong>{formatMoneyCents(result.investmentCents ?? 0)}</strong>
                    </p>
                    <p>
                      Receita incremental:{" "}
                      <strong>{formatMoneyCents(result.incrementalRevenueCents ?? 0)}</strong>
                    </p>
                    <p>
                      EBITDA incremental:{" "}
                      <strong>{formatMoneyCents(result.incrementalEbitdaCents ?? 0)}</strong>
                    </p>
                    <p>
                      ROI EBITDA:{" "}
                      <strong>
                        {result.incrementalEbitdaRoiBps == null
                          ? "N/D"
                          : `${(result.incrementalEbitdaRoiBps / 100).toLocaleString("pt-BR", { maximumFractionDigits: 1 })}%`}
                      </strong>
                    </p>
                    <p>
                      Payback:{" "}
                      <strong>
                        {result.paybackMonth == null ? "N/D" : `${result.paybackMonth} meses`}
                      </strong>
                    </p>
                    <p>
                      Caixa após investimento:{" "}
                      <strong>
                        {formatMoneyCents(result.endingCashAfterInvestmentCents ?? 0)}
                      </strong>
                    </p>
                  </div>
                ) : result.missingDrivers?.length ? (
                  <p className="mt-3 text-xs leading-5 text-muted-foreground">
                    Faltam premissas: {result.missingDrivers.join(", ")}
                  </p>
                ) : (
                  <p className="mt-3 text-xs leading-5 text-muted-foreground">
                    Configure o modelo deste produto antes de comparar capital.
                  </p>
                )}
                {index === 0 && result.status === "OK" ? (
                  <div className="mt-4 flex items-center gap-2 text-xs text-primary">
                    <TrendingUp className="size-3.5" />
                    Melhor combinação de segurança + ROI entre os casos informados
                  </div>
                ) : null}
              </div>
            ))}
          </div>
        ) : null}
      </div>
    </GlassCard>
  );
}
