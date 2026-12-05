import { Link } from "react-router-dom";
import { dueLabel, money, shortDate } from "./format";
import { customerLink, type UpcomingDue } from "./vehicle-dashboard-metrics";

export function UpcomingDueList({ items }: { items: readonly UpcomingDue[] }) {
  if (items.length === 0) {
    return <p className="vehicle-empty-line">Nenhum vencimento nos próximos 7 dias.</p>;
  }
  return (
    <ul className="vehicle-due-list" aria-label="Próximos vencimentos">
      {items.map((item) => (
        <li key={item.id} className="vehicle-due-item">
          <div className="vehicle-due-when">
            <strong>{dueLabel(item.daysUntilDue)}</strong>
            <small>{shortDate(item.dueDate)}</small>
          </div>
          <div className="vehicle-due-who">
            <Link className="strong-link" to={customerLink(item.customerAccountId)}>
              {item.customer}
            </Link>
            <small>
              {item.scheduleType === "VEHICLE_RENT" ? "Aluguel" : "Parcela"}{" "}
              {item.installmentCount
                ? `${item.sequence}/${item.installmentCount}`
                : `nº ${item.sequence}`}{" "}
              · {item.agreementNumber} · {item.asset}
            </small>
          </div>
          <strong className="vehicle-due-amount">{money(item.balanceCents)}</strong>
        </li>
      ))}
    </ul>
  );
}
