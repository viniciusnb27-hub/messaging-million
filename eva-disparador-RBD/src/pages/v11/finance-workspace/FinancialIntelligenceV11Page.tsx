import { useEffect, useMemo, useState } from "react";
import {
  BrainCircuit,
  ChartNoAxesCombined,
  CircleDollarSign,
  Gauge,
  Play,
  RefreshCw,
  Save,
  ShieldCheck,
  Sparkles,
  WalletCards,
} from "lucide-react";
import { useSearchParams } from "react-router-dom";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import { GlassCard, MetricCard, PageHeader, StatusBadge, SurfaceHint } from "@/components/eva";
import { V11ReadModelError, V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { FranchiseShareBasisPendingNotice } from "@/components/eva/FranchiseShareBasisPendingNotice";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { currentMonthRange, formatMoneyCents } from "@/lib/eva/v11/format";
import {
  FINANCIAL_DRIVER_DEFINITIONS,
  FINANCIAL_SCOPE_OPTIONS,
  type FinancialDecisionState,
  type FinancialDriverUnit,
  type FinancialScenarioCode,
  useFinancialIntelligence,
  useFinancialModelActions,
} from "@/lib/eva/financial-intelligence";
import { describeError } from "@/lib/eva/conversation-errors";

const scenarioOptions: { code: FinancialScenarioCode; label: string }[] = [
  { code: "base", label: "Base" },
  { code: "upside", label: "Upside" },
  { code: "downside", label: "Downside" },
  { code: "stress", label: "Stress" },
];

function parseNumber(value: string) {
  const normalized = value.replace(",", ".").trim();
  if (!normalized) return null;
  const number = Number(normalized);
  return Number.isFinite(number) ? number : null;
}

function decisionTone(state?: FinancialDecisionState) {
  if (state === "SAFE") return "success" as const;
  if (state === "WATCH") return "warning" as const;
  if (state === "RISK" || state === "BLOCK_RECOMMENDED") return "danger" as const;
  return "info" as const;
}

function readinessLabel(readiness?: string) {
  switch (readiness) {
    case "READY":
      return "Modelo pronto";
    case "FORECAST_NOT_GENERATED":
      return "Gerar forecast";
    case "MISSING_ASSUMPTIONS":
      return "Premissas pendentes";
    case "MODEL_VERSION_NOT_CONFIGURED":
      return "Versão pendente";
    default:
      return "Configurar modelo";
  }
}

export default function FinancialIntelligenceV11Page() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId;
  const period = currentMonthRange();
  const [params, setParams] = useSearchParams();

  const scopeKey = params.get("scope") ?? "consolidated";
  const scope =
    FINANCIAL_SCOPE_OPTIONS.find((item) => item.key === scopeKey) ?? FINANCIAL_SCOPE_OPTIONS[0];
  const scenario = (params.get("scenario") as FinancialScenarioCode | null) ?? "base";

  const query = useFinancialIntelligence({
    empresaId,
    productKey: scope.productKey,
    scenario,
    periodMonth: period.start,
  });
  const actions = useFinancialModelActions({
    empresaId,
    productKey: scope.productKey,
    scenario,
    periodMonth: period.start,
  });

  const summary = query.data;
  const [driverValues, setDriverValues] = useState<Record<string, string>>({});
  const [sourceRef, setSourceRef] = useState("EVA Flow");
  const [simulationQuestion, setSimulationQuestion] = useState(
    "Qual é o impacto financeiro deste cenário?",
  );
  const [simulationDriver, setSimulationDriver] = useState("new_paying_units_per_month");
  const [simulationValue, setSimulationValue] = useState("");

  useEffect(() => {
    const next: Record<string, string> = {};
    for (const assumption of summary?.assumptions ?? []) {
      if (assumption.periodMonth == null) next[assumption.driverKey] = String(assumption.value);
    }
    setDriverValues(next);
  }, [summary?.modelVersion?.id, summary?.selectedScenario?.id, summary?.assumptions]);

  const current = summary?.currentForecast ?? {};
  const missing = new Set(summary?.missingDrivers ?? []);
  const criticalDrivers = FINANCIAL_DRIVER_DEFINITIONS.filter((driver) => driver.critical);
  const advancedDrivers = FINANCIAL_DRIVER_DEFINITIONS.filter((driver) => !driver.critical);
  const first12 = (summary?.forecastMonths ?? []).slice(0, 12);

  const total12 = useMemo(
    () =>
      first12.reduce(
        (acc, month) => ({
          revenue: acc.revenue + (month.revenueCents ?? 0),
          ebitda: acc.ebitda + (month.ebitdaCents ?? 0),
          netCash: acc.netCash + (month.netCashFlowCents ?? 0),
        }),
        { revenue: 0, ebitda: 0, netCash: 0 },
      ),
    [first12],
  );

  const mutationError =
    actions.bootstrap.error ??
    actions.upsertAssumption.error ??
    actions.generateForecast.error ??
    actions.simulate.error;

  if (runtime.isLoading || query.isLoading) return <V11ReadModelLoading />;
  if (query.isError) {
    return (
      <V11ReadModelError
        message={query.error instanceof Error ? query.error.message : undefined}
        onRetry={() => void query.refetch()}
      />
    );
  }

  const changeScope = (key: string) => {
    const next = new URLSearchParams(params);
    next.set("scope", key);
    next.set("scenario", scenario);
    setParams(next);
  };

  const changeScenario = (code: FinancialScenarioCode) => {
    const next = new URLSearchParams(params);
    next.set("scope", scope.key);
    next.set("scenario", code);
    setParams(next);
  };

  const saveDriver = (driver: { key: string; unit: FinancialDriverUnit }) => {
    const value = parseNumber(driverValues[driver.key] ?? "");
    if (value == null || !summary?.modelVersion?.id) return;
    actions.upsertAssumption.mutate({
      modelVersionId: summary.modelVersion.id,
      driverKey: driver.key,
      value,
      unit: driver.unit,
      sourceRef,
      rationale: `Premissa ${scenario} atualizada pela superfície de planejamento EVA`,
    });
  };

  const runSimulation = () => {
    const value = parseNumber(simulationValue);
    if (value == null || !summary?.modelVersion?.id) return;
    actions.simulate.mutate({
      modelVersionId: summary.modelVersion.id,
      question: simulationQuestion,
      overrides: { [simulationDriver]: value },
    });
  };

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="EVA Financial Intelligence"
        title="Planejamento e inteligência financeira"
        description="Actuals do Finance V11, premissas versionadas, forecast determinístico e simulação DRY_RUN para a diretoria decidir com impacto econômico visível."
        meta={[
          { label: "Escopo", value: scope.label, tone: "info" },
          { label: "Cenário", value: scenario.toUpperCase(), tone: "neutral" },
          { label: "Efeitos reais", value: "OFF", tone: "success" },
        ]}
        actions={
          <Button
            variant="outline"
            size="icon"
            className="size-10"
            onClick={() => void query.refetch()}
            disabled={query.isFetching}
            aria-label="Atualizar inteligência financeira"
            title="Atualizar inteligência financeira"
          >
            <RefreshCw className={query.isFetching ? "size-4 animate-spin" : "size-4"} />
          </Button>
        }
      />

      <FranchiseShareBasisPendingNotice />

      <GlassCard className="p-4">
        <div className="flex flex-col gap-4 lg:flex-row lg:items-center lg:justify-between">
          <div className="flex flex-wrap gap-2">
            {FINANCIAL_SCOPE_OPTIONS.map((item) => (
              <Button
                key={item.key}
                size="sm"
                variant={scope.key === item.key ? "default" : "outline"}
                onClick={() => changeScope(item.key)}
              >
                {item.label}
              </Button>
            ))}
          </div>
          <div className="flex flex-wrap gap-2">
            {scenarioOptions.map((item) => (
              <Button
                key={item.code}
                size="sm"
                variant={scenario === item.code ? "secondary" : "ghost"}
                onClick={() => changeScenario(item.code)}
              >
                {item.label}
              </Button>
            ))}
          </div>
        </div>
      </GlassCard>

      <section
        className="grid gap-4 md:grid-cols-2 xl:grid-cols-4"
        aria-label="Resumo financeiro inteligente"
      >
        <MetricCard
          label="Receita realizada"
          value={formatMoneyCents(summary?.actuals?.revenueCents ?? 0)}
          helper="Finance V11 · competência atual"
          icon={CircleDollarSign}
          tone="success"
        />
        <MetricCard
          label="Receita forecast"
          value={formatMoneyCents(current.revenueCents ?? 0)}
          helper={`${scope.label} · ${scenario}`}
          icon={ChartNoAxesCombined}
          tone="info"
        />
        <MetricCard
          label="EBITDA forecast"
          value={formatMoneyCents(current.ebitdaCents ?? 0)}
          helper="Gerencial · não é saldo bancário"
          icon={Gauge}
          tone={(current.ebitdaCents ?? 0) >= 0 ? "success" : "warning"}
        />
        <MetricCard
          label="Caixa final projetado"
          value={formatMoneyCents(current.endingCashCents ?? 0)}
          helper="Derivado das premissas aprovadas"
          icon={WalletCards}
          tone={(current.endingCashCents ?? 0) >= 0 ? "success" : "warning"}
        />
      </section>

      <GlassCard className="p-5">
        <div className="flex flex-wrap items-start justify-between gap-4">
          <div>
            <div className="flex items-center gap-2">
              <BrainCircuit className="size-5 text-primary" />
              <h2 className="text-lg font-semibold">Estado do modelo</h2>
            </div>
            <p className="mt-1 text-sm text-muted-foreground">
              Finance V11 registra o realizado. Este motor apenas planeja, projeta e simula.
            </p>
          </div>
          <StatusBadge tone={summary?.readiness === "READY" ? "success" : "warning"}>
            {readinessLabel(summary?.readiness)}
          </StatusBadge>
        </div>

        {summary?.readiness === "MODEL_NOT_CONFIGURED" ? (
          <div className="mt-5 rounded-2xl border border-dashed border-border/80 p-5">
            <p className="font-medium">Ainda não existe um modelo para {scope.label}.</p>
            <p className="mt-1 text-sm text-muted-foreground">
              A EVA criará uma versão draft de 36 meses com Base, Upside, Downside e Stress. Nenhuma
              premissa financeira será inventada.
            </p>
            <Button
              className="mt-4"
              onClick={() => actions.bootstrap.mutate(`${scope.label} · Modelo Financeiro`)}
              disabled={actions.bootstrap.isPending}
            >
              <Sparkles className="mr-2 size-4" />
              Criar modelo versionado
            </Button>
          </div>
        ) : null}

        {summary?.modelVersion ? (
          <div className="mt-5 grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
            <div className="rounded-xl bg-muted/40 p-4">
              <p className="text-xs text-muted-foreground">Versão</p>
              <p className="mt-1 font-semibold">
                v{summary.modelVersion.version} · {summary.modelVersion.status}
              </p>
            </div>
            <div className="rounded-xl bg-muted/40 p-4">
              <p className="text-xs text-muted-foreground">Horizonte</p>
              <p className="mt-1 font-semibold">{summary.modelVersion.horizonMonths} meses</p>
            </div>
            <div className="rounded-xl bg-muted/40 p-4">
              <p className="text-xs text-muted-foreground">Premissas faltantes</p>
              <p className="mt-1 font-semibold">{summary.missingDrivers?.length ?? 0}</p>
            </div>
            <div className="rounded-xl bg-muted/40 p-4">
              <p className="text-xs text-muted-foreground">Cálculo</p>
              <p className="mt-1 font-semibold">Determinístico V1</p>
            </div>
          </div>
        ) : null}
      </GlassCard>

      {summary?.modelVersion ? (
        <section className="grid gap-4 xl:grid-cols-[minmax(0,1.3fr)_minmax(18rem,0.7fr)]">
          <GlassCard className="overflow-hidden p-0">
            <div className="border-b border-border/70 px-6 py-5">
              <div className="flex flex-wrap items-center justify-between gap-3">
                <div>
                  <h2 className="text-lg font-semibold">Premissas do cenário</h2>
                  <p className="mt-1 text-sm text-muted-foreground">
                    Diretoria aprova imediatamente; demais gestores submetem draft. Premissa sem
                    fonte continua explicitamente não verificada.
                  </p>
                </div>
                <div className="w-full max-w-xs">
                  <Input
                    value={sourceRef}
                    onChange={(event) => setSourceRef(event.target.value)}
                    placeholder="Fonte / documento"
                    aria-label="Fonte das premissas"
                  />
                </div>
              </div>
            </div>

            <div className="divide-y divide-border/60">
              {criticalDrivers.map((driver) => (
                <DriverRow
                  key={driver.key}
                  label={driver.label}
                  helper={driver.helper}
                  unit={driver.unit}
                  missing={missing.has(driver.key)}
                  value={driverValues[driver.key] ?? ""}
                  onValue={(value) =>
                    setDriverValues((currentValues) => ({ ...currentValues, [driver.key]: value }))
                  }
                  onSave={() => saveDriver(driver)}
                  saving={actions.upsertAssumption.isPending}
                />
              ))}
            </div>

            <details className="border-t border-border/70">
              <summary className="cursor-pointer px-6 py-4 text-sm font-medium">
                Drivers avançados por produto
              </summary>
              <div className="divide-y divide-border/60 border-t border-border/60">
                {advancedDrivers.map((driver) => (
                  <DriverRow
                    key={driver.key}
                    label={driver.label}
                    helper={driver.helper}
                    unit={driver.unit}
                    missing={false}
                    value={driverValues[driver.key] ?? ""}
                    onValue={(value) =>
                      setDriverValues((currentValues) => ({
                        ...currentValues,
                        [driver.key]: value,
                      }))
                    }
                    onSave={() => saveDriver(driver)}
                    saving={actions.upsertAssumption.isPending}
                  />
                ))}
              </div>
            </details>
          </GlassCard>

          <div className="space-y-4">
            <GlassCard className="p-5">
              <h2 className="font-semibold">Forecast</h2>
              <p className="mt-1 text-sm leading-6 text-muted-foreground">
                Só gera projeção persistida quando as premissas críticas do cenário estiverem
                aprovadas.
              </p>
              <Button
                className="mt-4 w-full"
                onClick={() => actions.generateForecast.mutate(summary.modelVersion!.id)}
                disabled={
                  actions.generateForecast.isPending || (summary.missingDrivers?.length ?? 0) > 0
                }
              >
                <Play className="mr-2 size-4" />
                Gerar forecast determinístico
              </Button>
            </GlassCard>

            <GlassCard className="p-5">
              <div className="flex items-center gap-2">
                <Sparkles className="size-4 text-primary" />
                <h2 className="font-semibold">Simulador financeiro</h2>
              </div>
              <p className="mt-1 text-sm leading-6 text-muted-foreground">
                Testa uma alteração sem salvar premissa e sem chamar banco, Pix, repasse ou
                provedor.
              </p>
              <div className="mt-4 space-y-3">
                <Textarea
                  value={simulationQuestion}
                  onChange={(event) => setSimulationQuestion(event.target.value)}
                  placeholder="Ex.: E se contratarmos mais vendedores?"
                />
                <select
                  className="h-10 w-full rounded-md border border-input bg-background px-3 text-sm"
                  value={simulationDriver}
                  onChange={(event) => setSimulationDriver(event.target.value)}
                >
                  {FINANCIAL_DRIVER_DEFINITIONS.map((driver) => (
                    <option key={driver.key} value={driver.key}>
                      {driver.label}
                    </option>
                  ))}
                </select>
                <Input
                  value={simulationValue}
                  onChange={(event) => setSimulationValue(event.target.value)}
                  inputMode="decimal"
                  placeholder="Novo valor do driver"
                />
                <Button
                  variant="secondary"
                  className="w-full"
                  onClick={runSimulation}
                  disabled={actions.simulate.isPending || !simulationValue.trim()}
                >
                  <BrainCircuit className="mr-2 size-4" />
                  Simular sem efeito real
                </Button>
              </div>

              {actions.simulate.data ? (
                <div className="mt-4 space-y-3 rounded-2xl border border-border/70 bg-muted/30 p-4">
                  <div className="flex items-center justify-between gap-3">
                    <span className="text-sm font-medium">Decisão assistida</span>
                    <StatusBadge tone={decisionTone(actions.simulate.data.decisionState)}>
                      {actions.simulate.data.decisionState ?? "HUMAN_APPROVAL_REQUIRED"}
                    </StatusBadge>
                  </div>
                  <div className="grid gap-2 text-sm sm:grid-cols-2">
                    <p>
                      Receita:{" "}
                      <strong>
                        {formatMoneyCents(actions.simulate.data.totalRevenueCents ?? 0)}
                      </strong>
                    </p>
                    <p>
                      EBITDA:{" "}
                      <strong>
                        {formatMoneyCents(actions.simulate.data.totalEbitdaCents ?? 0)}
                      </strong>
                    </p>
                    <p>
                      Caixa final:{" "}
                      <strong>
                        {formatMoneyCents(actions.simulate.data.endingCashCents ?? 0)}
                      </strong>
                    </p>
                    <p>
                      Caixa mínimo:{" "}
                      <strong>
                        {formatMoneyCents(actions.simulate.data.minimumCashCents ?? 0)}
                      </strong>
                    </p>
                  </div>
                  <p className="text-xs text-muted-foreground">
                    DRY_RUN · qualquer efeito real continua exigindo Policy + Command Bus + Finance
                    V11 + GO específico.
                  </p>
                </div>
              ) : null}
            </GlassCard>
          </div>
        </section>
      ) : null}

      {first12.length ? (
        <GlassCard className="overflow-hidden p-0">
          <div className="flex flex-wrap items-center justify-between gap-4 border-b border-border/70 px-6 py-5">
            <div>
              <h2 className="text-lg font-semibold">Primeiros 12 meses</h2>
              <p className="mt-1 text-sm text-muted-foreground">
                Visão do cenário {scenario} para {scope.label}.
              </p>
            </div>
            <div className="flex gap-2 text-xs">
              <StatusBadge tone={total12.ebitda >= 0 ? "success" : "warning"}>
                EBITDA 12m {formatMoneyCents(total12.ebitda)}
              </StatusBadge>
              <StatusBadge tone="info">Receita 12m {formatMoneyCents(total12.revenue)}</StatusBadge>
            </div>
          </div>
          <div className="min-w-0 overflow-x-auto">
            <table className="w-full min-w-[760px] text-sm">
              <thead className="bg-muted/35 text-left text-xs uppercase tracking-wide text-muted-foreground">
                <tr>
                  <th className="px-6 py-3">Mês</th>
                  <th className="px-4 py-3 text-right">Pagantes</th>
                  <th className="px-4 py-3 text-right">Receita</th>
                  <th className="px-4 py-3 text-right">Margem contribuição</th>
                  <th className="px-4 py-3 text-right">EBITDA</th>
                  <th className="px-4 py-3 text-right">Caixa final</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-border/60">
                {first12.map((month) => (
                  <tr key={month.periodMonth}>
                    <td className="px-6 py-3 font-medium">{month.periodMonth}</td>
                    <td className="px-4 py-3 text-right">
                      {Number(month.payingUnits ?? 0).toLocaleString("pt-BR", {
                        maximumFractionDigits: 1,
                      })}
                    </td>
                    <td className="px-4 py-3 text-right">
                      {formatMoneyCents(month.revenueCents ?? 0)}
                    </td>
                    <td className="px-4 py-3 text-right">
                      {formatMoneyCents(month.contributionMarginCents ?? 0)}
                    </td>
                    <td className="px-4 py-3 text-right">
                      {formatMoneyCents(month.ebitdaCents ?? 0)}
                    </td>
                    <td className="px-4 py-3 text-right font-medium">
                      {formatMoneyCents(month.endingCashCents ?? 0)}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </GlassCard>
      ) : null}

      {mutationError ? (
        <GlassCard className="border-destructive/40 p-4 text-sm text-destructive">
          {describeError(mutationError, "Não foi possível concluir a operação financeira.")}
        </GlassCard>
      ) : null}

      <GlassCard className="p-5">
        <div className="flex items-start gap-3">
          <ShieldCheck className="mt-0.5 size-5 text-primary" />
          <div>
            <h2 className="font-semibold">Autoridades preservadas</h2>
            <p className="mt-1 text-sm leading-6 text-muted-foreground">
              Realizado = Finance V11. Regras = Manual da EVA. Planejamento = EVA Financial
              Intelligence. Ações reais = Policy + Command Bus + Finance V11 com GO separado.
              Produto não substitui empresa, tenant ou entidade jurídica.
            </p>
          </div>
        </div>
      </GlassCard>

      <SurfaceHint
        title="EVA como sistema operacional do negócio"
        description="A superfície foi desenhada para a EVA responder o que aconteceu, onde estamos, para onde vamos e o que muda se a diretoria alterar uma decisão — sem transformar projeção em fato e sem movimentar dinheiro durante simulação."
      />
    </div>
  );
}

function DriverRow({
  label,
  helper,
  unit,
  missing,
  value,
  onValue,
  onSave,
  saving,
}: {
  label: string;
  helper: string;
  unit: FinancialDriverUnit;
  missing: boolean;
  value: string;
  onValue: (value: string) => void;
  onSave: () => void;
  saving: boolean;
}) {
  return (
    <div className="grid gap-3 px-6 py-4 md:grid-cols-[minmax(0,1fr)_9rem_auto] md:items-center">
      <div>
        <div className="flex flex-wrap items-center gap-2">
          <p className="font-medium">{label}</p>
          {missing ? <StatusBadge tone="warning">Obrigatória</StatusBadge> : null}
        </div>
        <p className="mt-1 text-xs text-muted-foreground">
          {helper} · unidade: {unit}
        </p>
      </div>
      <Input
        value={value}
        onChange={(event) => onValue(event.target.value)}
        inputMode="decimal"
        placeholder="N/D"
        aria-label={label}
      />
      <Button
        size="sm"
        variant="outline"
        onClick={onSave}
        disabled={saving || parseNumber(value) == null}
      >
        <Save className="mr-2 size-3.5" />
        Salvar
      </Button>
    </div>
  );
}
