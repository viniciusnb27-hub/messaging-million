import type { ReactNode } from "react";

export type VehicleKpiTone = "neutral" | "positive" | "warning" | "danger";

export function VehicleKpiCard({
  label,
  value,
  detail,
  tone = "neutral",
  icon,
  children,
}: {
  label: string;
  value: string;
  detail?: ReactNode;
  tone?: VehicleKpiTone;
  icon?: ReactNode;
  children?: ReactNode;
}) {
  return (
    <article className={`vehicle-kpi vehicle-kpi-${tone}`}>
      <header>
        <span>{label}</span>
        {icon && (
          <span className="vehicle-kpi-icon" aria-hidden="true">
            {icon}
          </span>
        )}
      </header>
      <strong>{value}</strong>
      {detail && <small>{detail}</small>}
      {children}
    </article>
  );
}
