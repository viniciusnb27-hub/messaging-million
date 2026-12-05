import type { ScheduledInstallment } from "@yatta/domain";
import { Info } from "lucide-react";
import type { ReactNode } from "react";
import type { ReceivablePlanSummary } from "../../lib/receivable-operations";
import { chargeCategoryLabels } from "../../lib/receivable-operations";
import { formatCentsBRL, formatIsoDate } from "../financing/format";

export function planLabel(plan: ReceivablePlanSummary): string {
  const origin =
    plan.scheduleType === "STANDALONE_CHARGE"
      ? `${plan.chargeCategory ? chargeCategoryLabels[plan.chargeCategory] : "Cobrança avulsa"}${
          plan.description ? ` · ${plan.description}` : ""
        }`
      : (plan.agreementNumber ?? "Contrato");
  const asset = plan.assetName ? ` · ${plan.assetName}` : "";
  return `${origin} — ${plan.customer}${asset}`;
}

export function PlanSelect({
  label,
  plans,
  value,
  onChange,
  emptyLabel,
}: {
  label: string;
  plans: ReceivablePlanSummary[];
  value: string;
  onChange: (planId: string) => void;
  emptyLabel: string;
}) {
  return (
    <label className="field">
      <span className="field-label">{label}</span>
      <select
        name="receivablePlanId"
        value={value}
        onChange={(event) => onChange(event.target.value)}
      >
        <option value="">{plans.length ? "Selecione" : emptyLabel}</option>
        {plans.map((plan) => (
          <option key={plan.id} value={plan.id}>
            {planLabel(plan)}
          </option>
        ))}
      </select>
    </label>
  );
}

export function Notice({ title, children }: { title: string; children: ReactNode }) {
  return (
    <div className="notice" role="status" aria-live="polite">
      <Info size={18} aria-hidden="true" />
      <div>
        <strong>{title}</strong>
        <p>{children}</p>
      </div>
    </div>
  );
}

export function Metric({ label, value, hint }: { label: string; value: string; hint?: string }) {
  return (
    <div className="metric-card">
      <span>{label}</span>
      <strong>{value}</strong>
      {hint && <small>{hint}</small>}
    </div>
  );
}

export function SchedulePreviewTable({
  schedule,
  caption,
}: {
  schedule: ScheduledInstallment[];
  caption: string;
}) {
  return (
    <div className="table-scroll">
      <table className="data-table">
        <caption className="sr-only">{caption}</caption>
        <thead>
          <tr>
            <th scope="col">Parcela</th>
            <th scope="col">Vencimento</th>
            <th scope="col">Valor</th>
            <th scope="col">Juros</th>
            <th scope="col">Amortização</th>
            <th scope="col">Saldo</th>
          </tr>
        </thead>
        <tbody>
          {schedule.map((item) => (
            <tr key={item.sequence}>
              <td>
                {item.sequence}/{schedule.length}
              </td>
              <td>{formatIsoDate(item.dueDate)}</td>
              <td>{formatCentsBRL(item.amountCents)}</td>
              <td>{formatCentsBRL(item.interestCents)}</td>
              <td>{formatCentsBRL(item.principalCents)}</td>
              <td>{formatCentsBRL(item.balanceAfterCents)}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

export function errorMessage(error: unknown, fallback: string): string {
  return error instanceof Error && error.message ? error.message : fallback;
}
