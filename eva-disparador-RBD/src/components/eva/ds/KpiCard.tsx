import type { LucideIcon } from "lucide-react";
import { MetricCard } from "@/components/eva/primitives";

/** Cartão de indicador (KPI) padrão: rótulo, valor grande, nota e variação opcional. */
export function KpiCard(props: {
  label: string;
  value: string | number;
  helper?: string;
  icon: LucideIcon;
  tone?: "neutral" | "info" | "success" | "warning" | "danger";
  delta?: string;
}) {
  return <MetricCard {...props} />;
}

/** Grade padrão dos KPIs: 1 coluna a 375px, 2 em tablet, 4 em 1440px. */
export function KpiGrid({ children }: { children: React.ReactNode }) {
  return <div className="grid gap-4 sm:grid-cols-2 xl:grid-cols-4">{children}</div>;
}
