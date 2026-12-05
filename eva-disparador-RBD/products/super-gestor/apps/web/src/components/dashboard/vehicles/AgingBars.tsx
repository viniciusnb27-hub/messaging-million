import { compactMoney, money, plural } from "./format";
import {
  agingBars,
  formatBasisPointsPercent,
  type AgingBucketSummary,
} from "./vehicle-dashboard-metrics";

/** Barras horizontais (CSS) da inadimplência por faixa de atraso. */
export function AgingBars({ buckets }: { buckets: readonly AgingBucketSummary[] }) {
  const bars = agingBars(buckets);
  const total = bars.reduce((sum, bar) => sum + bar.balanceCents, 0n);
  const installments = bars.reduce((sum, bar) => sum + bar.installments, 0);

  if (total === 0n) {
    return <p className="vehicle-empty-line">Nenhuma parcela em atraso. Carteira em dia.</p>;
  }

  return (
    <div className="vehicle-aging">
      <ul className="vehicle-aging-list" aria-label="Inadimplência por faixa de atraso">
        {bars.map((bar, index) => (
          <li key={bar.code} className="vehicle-aging-row">
            <span className="vehicle-aging-label">{bar.label}</span>
            <span className="vehicle-aging-track" aria-hidden="true">
              <span
                className={`vehicle-aging-fill vehicle-aging-fill-${index + 1}`}
                style={{ width: `${bar.widthPercent}%` }}
              />
            </span>
            <span className="vehicle-aging-value">
              <strong title={money(bar.balanceCents)}>{compactMoney(bar.balanceCents)}</strong>
              <small>
                {plural(bar.installments, "parcela", "parcelas")} ·{" "}
                {formatBasisPointsPercent(bar.shareBasisPoints)}
              </small>
            </span>
          </li>
        ))}
      </ul>
      <p className="vehicle-aging-total">
        Total vencido <strong>{money(total)}</strong> em{" "}
        {plural(installments, "parcela", "parcelas")}
      </p>
    </div>
  );
}
