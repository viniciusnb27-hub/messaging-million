import { money, plural } from "./format";
import {
  formatBasisPointsPercent,
  ratioBasisPoints,
  type FleetSummary,
  type OverdueRentalsSummary,
} from "./vehicle-dashboard-metrics";

const SEGMENTS = [
  { key: "rented", label: "Alugados" },
  { key: "available", label: "Disponíveis" },
  { key: "reserved", label: "Reservados" },
  { key: "maintenance", label: "Em manutenção" },
] as const;

/** Composição da frota em barra empilhada (CSS) e resumo dos aluguéis em atraso. */
export function FleetStatus({
  fleet,
  overdueRentals,
}: {
  fleet: FleetSummary;
  overdueRentals: OverdueRentalsSummary;
}) {
  const total = BigInt(fleet.fleetTotal);
  const segments = SEGMENTS.map((segment) => ({
    ...segment,
    count: fleet[segment.key],
    share: total === 0n ? 0 : ratioBasisPoints(BigInt(fleet[segment.key]), total),
  })).filter((segment) => segment.key !== "reserved" || segment.count > 0);

  return (
    <div className="vehicle-fleet">
      <div className="vehicle-fleet-head">
        <strong>{formatBasisPointsPercent(fleet.occupancyBasisPoints)}</strong>
        <span>
          de ocupação · {plural(fleet.fleetTotal, "veículo na frota", "veículos na frota")}
        </span>
      </div>
      {fleet.fleetTotal > 0 && (
        <div className="vehicle-fleet-bar" aria-hidden="true">
          {segments.map((segment) =>
            segment.count > 0 ? (
              <span
                key={segment.key}
                className={`vehicle-fleet-segment vehicle-fleet-${segment.key}`}
                style={{ width: `${segment.share / 100}%` }}
              />
            ) : null,
          )}
        </div>
      )}
      <dl className="vehicle-fleet-legend">
        {segments.map((segment) => (
          <div key={segment.key}>
            <dt>
              <span
                className={`vehicle-fleet-dot vehicle-fleet-${segment.key}`}
                aria-hidden="true"
              />
              {segment.label}
            </dt>
            <dd>{segment.count}</dd>
          </div>
        ))}
      </dl>
      <div
        className={`vehicle-fleet-alert ${overdueRentals.overdueInstallments > 0 ? "is-late" : ""}`}
      >
        {overdueRentals.overdueInstallments > 0 ? (
          <>
            <strong>
              {plural(overdueRentals.overdueContracts, "aluguel semanal", "aluguéis semanais")} em
              atraso
            </strong>
            <span>
              {money(overdueRentals.overdueBalanceCents)} em{" "}
              {plural(overdueRentals.overdueInstallments, "semana", "semanas")} · maior atraso{" "}
              {overdueRentals.maxDaysLate} dias
            </span>
          </>
        ) : (
          <>
            <strong>Aluguéis semanais em dia</strong>
            <span>
              {plural(fleet.activeWeeklyRentals, "contrato semanal", "contratos semanais")} ·{" "}
              {money(fleet.weeklyContractedCents)} por semana
            </span>
          </>
        )}
      </div>
    </div>
  );
}
