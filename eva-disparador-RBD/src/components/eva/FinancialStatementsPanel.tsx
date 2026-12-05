import { useEffect, useState } from "react";
import { BookOpenCheck, Play, Save, Scale } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { GlassCard, StatusBadge } from "@/components/eva";
import { formatMoneyCents } from "@/lib/eva/v11/format";
import {
  type FinancialAssumption,
  type FinancialDriverUnit,
  type FinancialScenarioCode,
  useFinancialModelActions,
} from "@/lib/eva/financial-intelligence";
import { useFinancialAdvancedActions } from "@/lib/eva/financial-intelligence-advanced";
import { describeError } from "@/lib/eva/conversation-errors";

const ACCOUNTING_DRIVERS: readonly {
  key: string;
  label: string;
  unit: FinancialDriverUnit;
  helper: string;
  group: "opening" | "monthly";
}[] = [
  {
    key: "opening_accounts_receivable_cents",
    label: "Contas a receber inicial",
    unit: "cents",
    helper: "Saldo de abertura",
    group: "opening",
  },
  {
    key: "opening_accounts_payable_cents",
    label: "Contas a pagar inicial",
    unit: "cents",
    helper: "Saldo de abertura",
    group: "opening",
  },
  {
    key: "opening_debt_cents",
    label: "Dívida inicial",
    unit: "cents",
    helper: "Saldo financeiro de abertura",
    group: "opening",
  },
  {
    key: "opening_fixed_assets_net_cents",
    label: "Ativo imobilizado líquido inicial",
    unit: "cents",
    helper: "Saldo de abertura",
    group: "opening",
  },
  {
    key: "opening_other_assets_cents",
    label: "Outros ativos iniciais",
    unit: "cents",
    helper: "Saldo de abertura",
    group: "opening",
  },
  {
    key: "opening_other_liabilities_cents",
    label: "Outros passivos iniciais",
    unit: "cents",
    helper: "Saldo de abertura",
    group: "opening",
  },
  {
    key: "opening_equity_cents",
    label: "Patrimônio líquido inicial",
    unit: "cents",
    helper: "Deve fechar com ativos e passivos de abertura",
    group: "opening",
  },
  {
    key: "dso_days",
    label: "Prazo médio de recebimento",
    unit: "count",
    helper: "Dias de contas a receber",
    group: "monthly",
  },
  {
    key: "dpo_days",
    label: "Prazo médio de pagamento",
    unit: "count",
    helper: "Dias de fornecedores",
    group: "monthly",
  },
  {
    key: "depreciation_cents",
    label: "Depreciação/amortização mensal",
    unit: "cents",
    helper: "Somente com política/fonte aprovada",
    group: "monthly",
  },
  {
    key: "interest_expense_cents",
    label: "Juros mensais",
    unit: "cents",
    helper: "Despesa financeira projetada",
    group: "monthly",
  },
  {
    key: "income_tax_cents",
    label: "IR/CS gerencial mensal",
    unit: "cents",
    helper: "Não inventar alíquota tributária",
    group: "monthly",
  },
  {
    key: "debt_principal_cents",
    label: "Amortização de principal",
    unit: "cents",
    helper: "Redução mensal da dívida",
    group: "monthly",
  },
  {
    key: "new_debt_draw_cents",
    label: "Nova dívida/captação",
    unit: "cents",
    helper: "Entrada de financiamento prevista",
    group: "monthly",
  },
  {
    key: "capital_injection_cents",
    label: "Aporte de capital",
    unit: "cents",
    helper: "Aporte previsto e aprovado",
    group: "monthly",
  },
  {
    key: "distribution_cents",
    label: "Distribuição projetada",
    unit: "cents",
    helper: "Somente planejamento; nunca autoriza distribuição",
    group: "monthly",
  },
  {
    key: "other_non_operating_cents",
    label: "Outros itens não operacionais",
    unit: "cents",
    helper: "Resultado não operacional mensal",
    group: "monthly",
  },
  {
    key: "other_assets_change_cents",
    label: "Variação de outros ativos",
    unit: "cents",
    helper: "Movimento mensal",
    group: "monthly",
  },
  {
    key: "other_liabilities_change_cents",
    label: "Variação de outros passivos",
    unit: "cents",
    helper: "Movimento mensal",
    group: "monthly",
  },
];

function displayValue(value: number, unit: FinancialDriverUnit) {
  if (unit === "cents") return String(value / 100);
  return String(value);
}

function persistValue(value: string, unit: FinancialDriverUnit) {
  const parsed = Number(value.replace(",", "."));
  if (!Number.isFinite(parsed)) return null;
  return unit === "cents" ? Math.round(parsed * 100) : parsed;
}

export function FinancialStatementsPanel({
  empresaId,
  productKey,
  periodMonth,
  scenario,
  modelVersionId,
  assumptions,
}: {
  empresaId?: string | null;
  productKey: string | null;
  periodMonth: string;
  scenario: FinancialScenarioCode;
  modelVersionId: string;
  assumptions: FinancialAssumption[];
}) {
  const modelActions = useFinancialModelActions({ empresaId, productKey, scenario, periodMonth });
  const advanced = useFinancialAdvancedActions(empresaId);
  const [sourceRef, setSourceRef] = useState("Contabilidade / EVA Flow");
  const [values, setValues] = useState<Record<string, string>>({});

  useEffect(() => {
    const next: Record<string, string> = {};
    for (const definition of ACCOUNTING_DRIVERS) {
      const assumption = assumptions.find(
        (item) => item.driverKey === definition.key && item.periodMonth == null,
      );
      if (assumption) next[definition.key] = displayValue(assumption.value, definition.unit);
    }
    setValues(next);
  }, [assumptions]);

  const result = advanced.projectedStatements.data;
  const first12 = result?.months?.slice(0, 12) ?? [];
  const openingDrivers = ACCOUNTING_DRIVERS.filter((item) => item.group === "opening");
  const monthlyDrivers = ACCOUNTING_DRIVERS.filter((item) => item.group === "monthly");

  const save = (definition: (typeof ACCOUNTING_DRIVERS)[number]) => {
    const value = persistValue(values[definition.key] ?? "", definition.unit);
    if (value == null) return;
    modelActions.upsertAssumption.mutate({
      modelVersionId,
      driverKey: definition.key,
      value,
      unit: definition.unit,
      sourceRef,
      rationale: `Premissa contábil ${scenario} atualizada na EVA Financial Intelligence`,
    });
  };

  return (
    <GlassCard className="overflow-hidden p-0">
      <div className="flex flex-wrap items-start justify-between gap-4 border-b border-border/70 px-6 py-5">
        <div>
          <div className="flex items-center gap-2">
            <BookOpenCheck className="size-5 text-primary" />
            <h2 className="text-lg font-semibold">Demonstrativos projetados</h2>
          </div>
          <p className="mt-1 max-w-3xl text-sm leading-6 text-muted-foreground">
            DRE, fluxo de caixa e balanço gerencial ligados ao mesmo cenário. Se faltar política
            contábil ou o balanço não fechar, a EVA bloqueia a leitura como demonstrativo completo.
          </p>
        </div>
        {result ? (
          <StatusBadge tone={result.status === "READY" ? "success" : "warning"}>
            {result.status}
          </StatusBadge>
        ) : null}
      </div>

      <div className="grid gap-4 p-6 lg:grid-cols-[minmax(0,1fr)_18rem]">
        <div className="space-y-3">
          <Input
            value={sourceRef}
            onChange={(event) => setSourceRef(event.target.value)}
            placeholder="Fonte das premissas contábeis"
            aria-label="Fonte das premissas contábeis"
          />
          <details className="rounded-2xl border border-border/70" open={!result?.months?.length}>
            <summary className="cursor-pointer px-4 py-3 text-sm font-semibold">
              Saldos de abertura
            </summary>
            <div className="divide-y divide-border/60 border-t border-border/60">
              {openingDrivers.map((definition) => (
                <AccountingDriverRow
                  key={definition.key}
                  definition={definition}
                  value={values[definition.key] ?? ""}
                  onChange={(value) =>
                    setValues((current) => ({ ...current, [definition.key]: value }))
                  }
                  onSave={() => save(definition)}
                  saving={modelActions.upsertAssumption.isPending}
                />
              ))}
            </div>
          </details>
          <details className="rounded-2xl border border-border/70">
            <summary className="cursor-pointer px-4 py-3 text-sm font-semibold">
              Premissas contábeis mensais
            </summary>
            <div className="divide-y divide-border/60 border-t border-border/60">
              {monthlyDrivers.map((definition) => (
                <AccountingDriverRow
                  key={definition.key}
                  definition={definition}
                  value={values[definition.key] ?? ""}
                  onChange={(value) =>
                    setValues((current) => ({ ...current, [definition.key]: value }))
                  }
                  onSave={() => save(definition)}
                  saving={modelActions.upsertAssumption.isPending}
                />
              ))}
            </div>
          </details>
        </div>

        <div className="space-y-3">
          <Button
            className="w-full"
            onClick={() => advanced.projectedStatements.mutate({ modelVersionId, scenario })}
            disabled={advanced.projectedStatements.isPending}
          >
            <Play className="mr-2 size-4" />
            Gerar demonstrativos
          </Button>
          <div className="rounded-2xl bg-muted/40 p-4 text-sm">
            <div className="flex items-center gap-2 font-medium">
              <Scale className="size-4 text-primary" />
              Controle de fechamento
            </div>
            <p className="mt-2 text-muted-foreground">
              Abertura: {formatMoneyCents(result?.openingBalanceDeltaCents ?? 0)}
            </p>
            <p className="mt-1 text-muted-foreground">
              Fechamento: {formatMoneyCents(result?.endingBalanceDeltaCents ?? 0)}
            </p>
          </div>
          {result?.missingAccountingDrivers?.length ? (
            <div className="rounded-2xl border border-dashed border-border/80 p-4 text-xs text-muted-foreground">
              <p className="font-medium text-foreground">Ainda falta fonte aprovada para:</p>
              <p className="mt-2 leading-5">{result.missingAccountingDrivers.join(", ")}</p>
            </div>
          ) : null}
          {advanced.projectedStatements.error ? (
            <p className="text-sm text-destructive">
              {describeError(advanced.projectedStatements.error, "Falha ao gerar demonstrativos.")}
            </p>
          ) : null}
        </div>
      </div>

      {first12.length ? (
        <div className="overflow-x-auto border-t border-border/70">
          <table className="w-full min-w-[920px] text-sm">
            <thead className="bg-muted/35 text-left text-xs uppercase tracking-wide text-muted-foreground">
              <tr>
                <th className="px-6 py-3">Mês</th>
                <th className="px-4 py-3 text-right">Receita</th>
                <th className="px-4 py-3 text-right">EBITDA</th>
                <th className="px-4 py-3 text-right">Lucro líquido</th>
                <th className="px-4 py-3 text-right">Caixa</th>
                <th className="px-4 py-3 text-right">Ativos</th>
                <th className="px-4 py-3 text-right">Passivo + PL</th>
                <th className="px-4 py-3 text-right">Check</th>
              </tr>
            </thead>
            <tbody className="divide-y divide-border/60">
              {first12.map((month) => (
                <tr key={month.periodMonth}>
                  <td className="px-6 py-3 font-medium">{month.periodMonth}</td>
                  <td className="px-4 py-3 text-right">
                    {formatMoneyCents(month.profitAndLoss.revenueCents)}
                  </td>
                  <td className="px-4 py-3 text-right">
                    {formatMoneyCents(month.profitAndLoss.ebitdaCents)}
                  </td>
                  <td className="px-4 py-3 text-right">
                    {formatMoneyCents(month.profitAndLoss.netIncomeCents)}
                  </td>
                  <td className="px-4 py-3 text-right">
                    {formatMoneyCents(month.cashFlow.endingCashCents)}
                  </td>
                  <td className="px-4 py-3 text-right">
                    {formatMoneyCents(month.balanceSheet.totalAssetsCents)}
                  </td>
                  <td className="px-4 py-3 text-right">
                    {formatMoneyCents(month.balanceSheet.totalLiabilitiesEquityCents)}
                  </td>
                  <td className="px-4 py-3 text-right font-medium">
                    {formatMoneyCents(month.balanceSheet.balanceCheckCents)}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ) : null}
    </GlassCard>
  );
}

function AccountingDriverRow({
  definition,
  value,
  onChange,
  onSave,
  saving,
}: {
  definition: (typeof ACCOUNTING_DRIVERS)[number];
  value: string;
  onChange: (value: string) => void;
  onSave: () => void;
  saving: boolean;
}) {
  return (
    <div className="grid gap-3 px-4 py-3 md:grid-cols-[minmax(0,1fr)_10rem_auto] md:items-center">
      <div>
        <p className="text-sm font-medium">{definition.label}</p>
        <p className="mt-1 text-xs text-muted-foreground">
          {definition.helper} · {definition.unit === "cents" ? "R$" : "dias/unidades"}
        </p>
      </div>
      <Input
        value={value}
        onChange={(event) => onChange(event.target.value)}
        inputMode="decimal"
        placeholder={definition.unit === "cents" ? "0,00" : "0"}
        aria-label={definition.label}
      />
      <Button
        size="sm"
        variant="outline"
        onClick={onSave}
        disabled={saving || persistValue(value, definition.unit) == null}
      >
        <Save className="mr-2 size-3.5" />
        Salvar
      </Button>
    </div>
  );
}
