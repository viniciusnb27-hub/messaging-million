import { useQueryClient } from "@tanstack/react-query";
import { Calculator, CheckCircle2, LoaderCircle } from "lucide-react";
import { useMemo, useState } from "react";
import { toast } from "sonner";
import { useTenantRuntime } from "../../config/TenantRuntime";
import type { EarlyPayoffMode, EarlyPayoffQuote } from "../../lib/early-payoff";
import { formatCentsBRL, formatIsoDate } from "../financing/format";
import { formatBasisPointsAsPercent } from "../financing/percent";
import { Button, Field } from "../ui";
import { todayIso } from "./drafts";
import { useIdempotencyKey, useReceivablePlans } from "./hooks";
import { executeEarlyPayoff, quoteEarlyPayoff, type EarlyPayoffRequest } from "./service";
import { Metric, Notice, PlanSelect, errorMessage } from "./shared";

type SettlementMode = "CHARGE" | "PAID_OFFLINE";

const paymentMethods = [
  ["PIX", "Pix"],
  ["CASH", "Dinheiro"],
  ["TRANSFER", "Transferência"],
  ["CARD", "Cartão"],
  ["OTHER", "Outro"],
] as const;

function sameRequest(a: EarlyPayoffRequest | null, b: EarlyPayoffRequest): boolean {
  return (
    a !== null &&
    a.receivablePlanId === b.receivablePlanId &&
    a.asOfDate === b.asOfDate &&
    a.mode === b.mode &&
    (a.mode === "TOTAL" || a.installmentCount === b.installmentCount)
  );
}

/**
 * Quitação antecipada de venda parcelada (CDC art. 52 § 2º): o operador simula,
 * confere o valor presente das parcelas e só então confirma.
 */
export function EarlyPayoffPanel() {
  const { tenant } = useTenantRuntime();
  const queryClient = useQueryClient();
  const plans = useReceivablePlans();
  const salePlans = useMemo(
    () =>
      (plans.data ?? []).filter(
        (plan) => plan.scheduleType === "VEHICLE_SALE" && plan.status === "ACTIVE",
      ),
    [plans.data],
  );

  const [planId, setPlanId] = useState("");
  const [asOfDate, setAsOfDate] = useState(() => todayIso());
  const [mode, setMode] = useState<EarlyPayoffMode>("TOTAL");
  const [count, setCount] = useState("1");
  const [settlement, setSettlement] = useState<SettlementMode>("CHARGE");
  const [paymentMethod, setPaymentMethod] = useState("PIX");
  const [quote, setQuote] = useState<{
    request: EarlyPayoffRequest;
    value: EarlyPayoffQuote;
  } | null>(null);
  const [simulating, setSimulating] = useState(false);
  const [confirming, setConfirming] = useState(false);
  const idempotency = useIdempotencyKey("payoff");

  const plan = salePlans.find((item) => item.id === planId);
  const request: EarlyPayoffRequest = {
    receivablePlanId: planId,
    asOfDate,
    mode,
    ...(mode === "LAST_N" ? { installmentCount: Number.parseInt(count, 10) || 0 } : {}),
  };
  const quoteIsCurrent = quote !== null && sameRequest(quote.request, request);
  const today = todayIso();
  const blockedByOverdue =
    quoteIsCurrent && mode === "TOTAL" && (quote?.value.overdue.length ?? 0) > 0;
  const dateError =
    asOfDate < today
      ? "A quitação não pode ter data no passado."
      : settlement === "PAID_OFFLINE" && asOfDate !== today
        ? "Pagamento recebido fora do gateway é registrado com a data de hoje."
        : null;

  async function simulate() {
    if (!planId) {
      toast.error("Selecione o contrato.");
      return;
    }
    setSimulating(true);
    try {
      const value = await quoteEarlyPayoff(tenant.slug, request);
      setQuote({ request, value });
    } catch (error) {
      setQuote(null);
      toast.error(errorMessage(error, "Não foi possível simular a quitação."));
    } finally {
      setSimulating(false);
    }
  }

  async function confirm() {
    if (!quote || !quoteIsCurrent) return;
    setConfirming(true);
    try {
      const body = {
        ...quote.request,
        settlementMode: settlement,
        ...(settlement === "PAID_OFFLINE" ? { paymentMethod } : {}),
        expectedPayoffCents: quote.value.presentValueCents,
      };
      const result = await executeEarlyPayoff(tenant.slug, {
        ...body,
        idempotencyKey: idempotency.keyFor(body),
      });
      idempotency.reset();
      toast.success(
        settlement === "CHARGE"
          ? `Quitação ${result.operationNumber} criada: cobrança única de ${formatCentsBRL(quote.value.presentValueCents)}.`
          : `Quitação ${result.operationNumber} registrada como paga.`,
      );
      setQuote(null);
      await queryClient.invalidateQueries({ queryKey: ["receivable-operation-plans"] });
      await queryClient.invalidateQueries({ queryKey: ["receivable-operation-installments"] });
    } catch (error) {
      toast.error(errorMessage(error, "Não foi possível confirmar a quitação."));
    } finally {
      setConfirming(false);
    }
  }

  return (
    <div className="grid gap-5">
      <p className="m-0 text-sm text-[var(--muted)]">
        As parcelas a vencer são trazidas a valor presente pela taxa do contrato, com redução
        proporcional dos juros (CDC, art. 52, § 2º). Parcelas vencidas seguem a cobrança normal.
      </p>

      <div className="form-grid">
        <PlanSelect
          label="Venda parcelada"
          plans={salePlans}
          value={planId}
          onChange={(value) => {
            setPlanId(value);
            setQuote(null);
          }}
          emptyLabel={plans.isLoading ? "Carregando..." : "Nenhuma venda parcelada ativa"}
        />
        <Field label="Data da quitação" error={dateError ?? undefined}>
          <input
            type="date"
            name="asOfDate"
            min={today}
            value={asOfDate}
            onChange={(event) => setAsOfDate(event.target.value)}
          />
        </Field>
        <Field label="O que quitar">
          <select
            name="mode"
            value={mode}
            onChange={(event) => setMode(event.target.value as EarlyPayoffMode)}
          >
            <option value="TOTAL">Todas as parcelas a vencer</option>
            <option value="LAST_N">Últimas parcelas (amortização parcial)</option>
          </select>
        </Field>
        {mode === "LAST_N" && (
          <Field label="Quantidade de parcelas finais">
            <input
              type="number"
              name="installmentCount"
              min={1}
              value={count}
              onChange={(event) => setCount(event.target.value)}
            />
          </Field>
        )}
      </div>

      {plan && (
        <p className="m-0 text-sm text-[var(--muted)]">
          Taxa do contrato: {formatBasisPointsAsPercent(plan.financingMonthlyRateBasisPoints)}% a.m.
          · {plan.openInstallments} parcela(s) em aberto · saldo{" "}
          {formatCentsBRL(plan.openBalanceCents)}
        </p>
      )}

      <div className="card-actions">
        <Button
          variant="secondary"
          disabled={simulating || !planId}
          onClick={() => void simulate()}
        >
          {simulating ? (
            <LoaderCircle className="animate-spin" size={16} />
          ) : (
            <Calculator size={16} />
          )}
          {simulating ? "Simulando..." : "Simular quitação"}
        </Button>
      </div>

      {quote && !quoteIsCurrent && (
        <Notice title="Simulação desatualizada">
          Os dados mudaram depois da simulação. Simule novamente antes de confirmar.
        </Notice>
      )}

      {quote && quoteIsCurrent && (
        <section className="grid gap-4" aria-label="Simulação da quitação" aria-live="polite">
          <div className="grid grid-cols-1 gap-3 sm:grid-cols-3">
            <Metric
              label="Valor para quitar"
              value={formatCentsBRL(quote.value.presentValueCents)}
              hint={`${quote.value.lines.length} parcela(s) em ${formatIsoDate(quote.value.asOfDate)}`}
            />
            <Metric
              label="Desconto de juros"
              value={formatCentsBRL(quote.value.discountCents)}
              hint={`Taxa ${formatBasisPointsAsPercent(quote.value.monthlyRateBasisPoints)}% a.m.`}
            />
            <Metric
              label="Valor nominal"
              value={formatCentsBRL(quote.value.nominalCents)}
              hint={
                quote.value.remainingFutureInstallments > 0
                  ? `${quote.value.remainingFutureInstallments} parcela(s) seguem no cronograma`
                  : "Nenhuma parcela a vencer restante"
              }
            />
          </div>

          <div className="table-scroll">
            <table className="data-table">
              <caption className="sr-only">Parcelas antecipadas</caption>
              <thead>
                <tr>
                  <th scope="col">Parcela</th>
                  <th scope="col">Vencimento</th>
                  <th scope="col">Dias antecipados</th>
                  <th scope="col">Saldo</th>
                  <th scope="col">Valor presente</th>
                  <th scope="col">Desconto</th>
                </tr>
              </thead>
              <tbody>
                {quote.value.lines.map((line) => (
                  <tr key={line.installmentId}>
                    <td>{line.sequence}</td>
                    <td>{formatIsoDate(line.dueDate)}</td>
                    <td>{line.daysAhead}</td>
                    <td>{formatCentsBRL(line.balanceCents)}</td>
                    <td>{formatCentsBRL(line.presentValueCents)}</td>
                    <td>{formatCentsBRL(line.discountCents)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          {quote.value.overdue.length > 0 && (
            <Notice title="Parcelas vencidas fora da quitação">
              {`${quote.value.overdue.map((line) => line.sequence).join(", ")}: ${formatCentsBRL(quote.value.overdueBalanceCents)} em aberto, cobradas com multa e mora pela cobrança normal.`}
              {mode === "TOTAL" ? " Para quitar tudo, regularize essas parcelas antes." : ""}
            </Notice>
          )}

          <div className="form-grid">
            <Field label="Como será pago">
              <select
                name="settlementMode"
                value={settlement}
                onChange={(event) => setSettlement(event.target.value as SettlementMode)}
              >
                <option value="CHARGE">Gerar cobrança única pelo gateway</option>
                <option value="PAID_OFFLINE">Pagamento já recebido</option>
              </select>
            </Field>
            {settlement === "PAID_OFFLINE" && (
              <Field label="Forma de pagamento">
                <select
                  name="paymentMethod"
                  value={paymentMethod}
                  onChange={(event) => setPaymentMethod(event.target.value)}
                >
                  {paymentMethods.map(([code, label]) => (
                    <option key={code} value={code}>
                      {label}
                    </option>
                  ))}
                </select>
              </Field>
            )}
          </div>

          <div className="card-actions">
            <Button
              disabled={confirming || blockedByOverdue || Boolean(dateError)}
              onClick={() => void confirm()}
            >
              {confirming ? (
                <LoaderCircle className="animate-spin" size={16} />
              ) : (
                <CheckCircle2 size={16} />
              )}
              {confirming
                ? "Confirmando..."
                : `Confirmar quitação de ${formatCentsBRL(quote.value.presentValueCents)}`}
            </Button>
          </div>
        </section>
      )}
    </div>
  );
}
