// Consultation prices configured per agent (agent_clinic_config.pricing_rules).
// Since 2026-10-15 (Éden v2, D5/D7/D8/D10) the two numbers mean
// original_price = preço para quem não é assinante, promo_price = preço para assinante.
// They are shown as plain prices, never as a "de X por Y" promotion.
export type ClinicPricingRule = {
  label?: string;
  original_price?: number;
  promo_price?: number;
};

export function formatBrl(value: number): string {
  return `R$${value.toFixed(2).replace(".", ",")}`;
}

export function formatClinicPrice(rule: ClinicPricingRule | null | undefined): string {
  if (!rule) return "";
  const full = typeof rule.original_price === "number" ? rule.original_price : null;
  const subscriber = typeof rule.promo_price === "number" ? rule.promo_price : null;
  if (full !== null && subscriber !== null && full !== subscriber)
    return `${formatBrl(full)}; assinante: ${formatBrl(subscriber)}`;
  const only = full ?? subscriber;
  return only === null ? "" : formatBrl(only);
}

export function formatClinicPricingList(rules: ClinicPricingRule[] | null | undefined): string {
  return (
    (rules || [])
      .filter(
        (r) => r && (typeof r.original_price === "number" || typeof r.promo_price === "number"),
      )
      .map((r) => `- ${r.label || "Consulta"}: ${formatClinicPrice(r)}`)
      .join("\n") || "Nenhuma regra de preço configurada."
  );
}
