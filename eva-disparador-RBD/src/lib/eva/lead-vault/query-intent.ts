import type { LeadVaultFilters } from "./types";
export type LeadVaultQueryPlan = {
  schemaVersion: 1;
  normalizedQuery: string;
  filters: Partial<LeadVaultFilters>;
  confidence: number;
  source: "DETERMINISTIC" | "LLM_PROPOSAL";
  explanation: string;
  unresolvedTerms: string[];
  externalEffects: false;
};
const normalize = (q: string) =>
  q
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, 500);
export function interpretLeadVaultQueryDeterministically(query: string): LeadVaultQueryPlan {
  const normalizedQuery = normalize(query);
  const filters: Partial<LeadVaultFilters> = {};
  const matched: string[] = [];
  if (/\bmei\b/.test(normalizedQuery)) {
    filters.mei = "YES";
    matched.push("MEI");
  }
  if (/ifood/.test(normalizedQuery)) {
    filters.ifood = "YES";
    matched.push("iFood");
  }
  if (/whatsapp|celular valido|telefone valido/.test(normalizedQuery)) {
    filters.phone = "VALID_MOBILE";
    matched.push("WhatsApp válido");
  }
  if (/restaurante|pizzaria|alimentacao/.test(normalizedQuery)) {
    filters.market = "FOOD_SERVICE";
    matched.push("Alimentação");
  } else if (/motoboy|entrega|delivery/.test(normalizedQuery)) {
    filters.market = "DELIVERY_LOGISTICS";
    matched.push("Entregas");
  } else if (/beleza|estetica|salao/.test(normalizedQuery)) {
    filters.market = "BEAUTY";
    matched.push("Beleza");
  } else if (/saude|medico|clinica/.test(normalizedQuery)) {
    filters.market = "HEALTH";
    matched.push("Saúde");
  }
  if (/fit alto|alta oportunidade|melhor fit/.test(normalizedQuery)) {
    filters.fit = "HIGH";
    matched.push("Fit alto");
  }
  const confidence = Math.min(0.98, 0.35 + matched.length * 0.12);
  return {
    schemaVersion: 1,
    normalizedQuery,
    filters,
    confidence,
    source: "DETERMINISTIC",
    explanation: matched.length
      ? `Filtros reconhecidos: ${matched.join(", ")}. A contagem deve ser calculada pelo Lead Data API.`
      : "Nenhum filtro seguro foi reconhecido.",
    unresolvedTerms: matched.length ? [] : normalizedQuery ? [normalizedQuery] : [],
    externalEffects: false,
  };
}
export function validateLeadVaultQueryPlan(value: unknown): LeadVaultQueryPlan | null {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  const p = value as Partial<LeadVaultQueryPlan>;
  return p.schemaVersion === 1 &&
    p.externalEffects === false &&
    typeof p.normalizedQuery === "string" &&
    typeof p.confidence === "number" &&
    p.confidence >= 0 &&
    p.confidence <= 1 &&
    (p.source === "DETERMINISTIC" || p.source === "LLM_PROPOSAL") &&
    typeof p.explanation === "string" &&
    Array.isArray(p.unresolvedTerms) &&
    !!p.filters &&
    typeof p.filters === "object"
    ? (p as LeadVaultQueryPlan)
    : null;
}
