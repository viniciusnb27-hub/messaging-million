import { Link } from "react-router-dom";
import { money, plural, shortDate } from "./format";
import { AGING_BUCKETS, customerLink, type OverdueCustomer } from "./vehicle-dashboard-metrics";

function bucketLabel(code: OverdueCustomer["agingBucket"]): string {
  return AGING_BUCKETS.find((bucket) => bucket.code === code)?.label ?? "—";
}

export function TopOverdueList({ items }: { items: readonly OverdueCustomer[] }) {
  if (items.length === 0) {
    return <p className="vehicle-empty-line">Nenhum cliente em atraso.</p>;
  }
  return (
    <ul className="vehicle-due-list" aria-label="Maiores atrasos">
      {items.map((item) => (
        <li key={item.counterpartyId} className="vehicle-due-item">
          <div className="vehicle-due-when vehicle-due-late">
            <strong>{item.maxDaysLate} d</strong>
            <small>{bucketLabel(item.agingBucket)}</small>
          </div>
          <div className="vehicle-due-who">
            <Link className="strong-link" to={customerLink(item.customerAccountId)}>
              {item.customer}
            </Link>
            <small>
              {plural(item.overdueInstallments, "parcela vencida", "parcelas vencidas")} · desde{" "}
              {shortDate(item.oldestDueDate, true)}
              {item.agreementNumbers ? ` · ${item.agreementNumbers}` : ""}
            </small>
          </div>
          <div className="vehicle-due-amount">
            <strong>{money(item.overdueBalanceCents)}</strong>
            {item.updatedAmountCents > item.overdueBalanceCents && (
              <small>Atualizado {money(item.updatedAmountCents)}</small>
            )}
          </div>
        </li>
      ))}
    </ul>
  );
}
