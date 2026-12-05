import { ChevronDown, Info } from "lucide-react";
import { useState } from "react";
import type { InstallmentPreview } from "./payment-conditions";
import { formatCentsBRL, formatIsoDate } from "./format";
import "./financing.css";

/**
 * Prévia do cronograma. No computador mostra a tabela completa; no celular cada
 * parcela vira um cartão com parcela, vencimento e valor, e juros, amortização e
 * saldo abrem no botão de detalhes (sem rolagem lateral). Valores em reais
 * nunca quebram entre "R$" e o número.
 */
export function InstallmentSchedulePreview({ preview }: { preview: InstallmentPreview }) {
  const [expanded, setExpanded] = useState<ReadonlySet<number>>(() => new Set());

  if (preview.status === "invalid") {
    return (
      <div className="notice" role="status" aria-live="polite">
        <Info size={18} aria-hidden="true" />
        <div>
          <strong>Prévia das parcelas</strong>
          <p>{preview.message}</p>
        </div>
      </div>
    );
  }

  const { plan, schedule, summary } = preview;
  const isCash = plan.saleMode === "CASH";
  const allExpanded = schedule.length > 0 && schedule.every((item) => expanded.has(item.sequence));

  function toggle(sequence: number) {
    setExpanded((current) => {
      const next = new Set(current);
      if (next.has(sequence)) next.delete(sequence);
      else next.add(sequence);
      return next;
    });
  }

  return (
    <section className="grid gap-4" aria-label="Prévia das parcelas" aria-live="polite">
      <div className="grid grid-cols-1 gap-3 sm:grid-cols-2 xl:grid-cols-4">
        <div className="metric-card fin-metric" data-testid="preview-installment">
          <span>{isCash ? "Valor do pagamento" : "Valor da parcela"}</span>
          <strong className="fin-money">{formatCentsBRL(summary.installmentAmountCents)}</strong>
          <small>
            {isCash ? (
              "Pagamento à vista"
            ) : (
              <>
                {plan.installmentCount}x de{" "}
                <span className="fin-money">{formatCentsBRL(summary.installmentAmountCents)}</span>
              </>
            )}
            {summary.hasRoundingAdjustment ? " · ajuste de centavos em uma parcela" : ""}
          </small>
        </div>
        <div className="metric-card fin-metric" data-testid="preview-total-paid">
          <span>Total pago</span>
          <strong className="fin-money">{formatCentsBRL(summary.totalPaidCents)}</strong>
          <small>
            {summary.downPaymentCents > 0n ? (
              <>
                Inclui entrada de{" "}
                <span className="fin-money">{formatCentsBRL(summary.downPaymentCents)}</span>
              </>
            ) : (
              "Sem entrada"
            )}
          </small>
        </div>
        <div className="metric-card fin-metric" data-testid="preview-total-interest">
          <span>Total de juros</span>
          <strong className="fin-money">{formatCentsBRL(summary.totalInterestCents)}</strong>
          <small>
            {plan.terms.financingMonthlyRateBasisPoints > 0 ? "Tabela Price" : "Sem juros"}
          </small>
        </div>
        <div className="metric-card fin-metric" data-testid="preview-principal">
          <span>{isCash ? "Valor da venda" : "Valor financiado"}</span>
          <strong className="fin-money">{formatCentsBRL(summary.principalCents)}</strong>
          <small>
            Preço <span className="fin-money">{formatCentsBRL(plan.salePriceCents)}</span>
          </small>
        </div>
      </div>

      <div className="fin-schedule-actions">
        <button
          type="button"
          className="fin-link-button"
          aria-pressed={allExpanded}
          onClick={() =>
            setExpanded(allExpanded ? new Set() : new Set(schedule.map((item) => item.sequence)))
          }
        >
          {allExpanded ? "Ocultar detalhes das parcelas" : "Ver juros e saldo de todas"}
        </button>
      </div>

      <div className="table-scroll fin-schedule-scroll">
        <table className="data-table fin-schedule">
          <caption className="sr-only">Cronograma das parcelas</caption>
          <thead>
            <tr>
              <th scope="col" className="fin-toggle-cell">
                <span className="sr-only">Detalhes</span>
              </th>
              <th scope="col">Parcela</th>
              <th scope="col">Vencimento</th>
              <th scope="col">Valor</th>
              <th scope="col">Juros</th>
              <th scope="col">Amortização</th>
              <th scope="col">Saldo</th>
            </tr>
          </thead>
          <tbody>
            {schedule.map((item) => {
              const open = expanded.has(item.sequence);
              const label = `${item.sequence}/${schedule.length}`;
              return (
                <tr key={item.sequence} data-expanded={open ? "true" : undefined}>
                  <td className="fin-toggle-cell">
                    <button
                      type="button"
                      className="fin-toggle"
                      aria-expanded={open}
                      aria-label={`${open ? "Ocultar" : "Ver"} juros, amortização e saldo da parcela ${label}`}
                      onClick={() => toggle(item.sequence)}
                    >
                      <ChevronDown size={18} aria-hidden="true" />
                    </button>
                  </td>
                  <td className="fin-cell-sequence">{label}</td>
                  <td className="fin-cell-due">{formatIsoDate(item.dueDate)}</td>
                  <td className="fin-cell-amount fin-money">{formatCentsBRL(item.amountCents)}</td>
                  <td className="fin-cell-detail fin-money" data-label="Juros">
                    {formatCentsBRL(item.interestCents)}
                  </td>
                  <td className="fin-cell-detail fin-money" data-label="Amortização">
                    {formatCentsBRL(item.principalCents)}
                  </td>
                  <td className="fin-cell-detail fin-money" data-label="Saldo">
                    {formatCentsBRL(item.balanceAfterCents)}
                  </td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
    </section>
  );
}
