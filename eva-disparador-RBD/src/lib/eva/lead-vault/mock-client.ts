import type {
  LeadDataClient,
  LeadVaultFilters,
  LeadVaultOverview,
  LeadVaultPreset,
  LeadVaultSampleRow,
  LeadVaultSegmentResult,
} from "./types";
const NOW = "2026-08-30T00:00:00-03:00";
export const LEAD_VAULT_PRESETS: LeadVaultPreset[] = [
  {
    id: "ifood-restaurants-whatsapp",
    title: "Restaurantes iFood",
    description: "iFood + alimentação + WhatsApp válido.",
    filters: { ifood: "YES", market: "FOOD_SERVICE", phone: "VALID_MOBILE" },
  },
  {
    id: "mei-delivery-whatsapp",
    title: "Motoboys MEI",
    description: "MEI + entregas/logística + WhatsApp válido.",
    filters: { mei: "YES", market: "DELIVERY_LOGISTICS", phone: "VALID_MOBILE" },
  },
  {
    id: "mei-beauty-whatsapp",
    title: "Beleza MEI",
    description: "MEI + beleza/estética + WhatsApp válido.",
    filters: { mei: "YES", market: "BEAUTY", phone: "VALID_MOBILE" },
  },
  {
    id: "health-whatsapp",
    title: "Saúde",
    description: "Saúde + WhatsApp válido.",
    filters: { market: "HEALTH", phone: "VALID_MOBILE" },
  },
  {
    id: "mobimedical-fit-high",
    title: "Fit MobiMedical alto",
    description: "Leads com fit alto e WhatsApp válido.",
    filters: { fit: "HIGH", phone: "VALID_MOBILE" },
  },
];
const overview: LeadVaultOverview = {
  dataMode: "DEMO",
  sourceLabel: "DEMO_DATA · Fixture local — contrato Lead Data",
  freshness: "UNKNOWN",
  observedAt: NOW,
  metrics: [
    {
      key: "total",
      label: "Total da base",
      value: 66234981,
      helper: "Universo conhecido",
      evidenceClass: "FACT",
    },
    {
      key: "active",
      label: "CNPJs ativos",
      value: 52418210,
      helper: "Situação cadastral ativa",
      evidenceClass: "FACT",
    },
    { key: "mei", label: "MEIs", value: 18735401, helper: "Status MEI", evidenceClass: "FACT" },
    {
      key: "ifood",
      label: "Com dados iFood",
      value: 1824730,
      helper: "Fonte iFood associada",
      evidenceClass: "FACT",
    },
    {
      key: "whatsappValid",
      label: "WhatsApp válido",
      value: 27482190,
      helper: "VALID_MOBILE",
      evidenceClass: "DERIVED_RULE",
    },
    {
      key: "eligible",
      label: "Elegíveis agora",
      value: 18473204,
      helper: "Após gates operacionais",
      evidenceClass: "DERIVED_RULE",
    },
  ],
  geography: [],
  markets: [],
  ifood: [],
  quality: [
    { label: "CNPJ válido", valuePct: 99.1, helper: "Identidade básica" },
    { label: "CNAE conhecido", valuePct: 97.8, helper: "Classificação" },
    { label: "WhatsApp válido", valuePct: 53.7, helper: "VALID_MOBILE" },
  ],
};
const rows: LeadVaultSampleRow[] = [
  {
    id: "demo-1",
    displayName: "Restaurante Exemplo Alfa",
    cnpj: "00.000.000/0001-00",
    uf: "MG",
    city: "Belo Horizonte",
    market: "Alimentação",
    cnae: "5611-2/01",
    mei: false,
    ifood: true,
    phoneClass: "VALID_MOBILE",
    fit: "HIGH",
    evidenceClass: "FACT",
  },
  {
    id: "demo-2",
    displayName: "Entregas Exemplo Beta",
    cnpj: "11.111.111/0001-11",
    uf: "SP",
    city: "Campinas",
    market: "Entregas / Motoboys",
    cnae: "5320-2/02",
    mei: true,
    ifood: false,
    phoneClass: "VALID_MOBILE",
    fit: "HIGH",
    evidenceClass: "DERIVED_RULE",
  },
];
function result(filters: LeadVaultFilters, estimated: boolean): LeadVaultSegmentResult {
  let factor = filters.activeOnly ? 0.79 : 1;
  if (filters.mei === "YES") factor *= 0.36;
  if (filters.ifood === "YES") factor *= 0.035;
  if (filters.phone === "VALID_MOBILE") factor *= 0.54;
  if (filters.fit === "HIGH") factor *= 0.22;
  const universe = Math.max(1, Math.round(66234981 * factor));
  return {
    universe,
    contactable: Math.round(universe * 0.914),
    eligible: Math.round(universe * 0.895),
    suppressed: Math.round(universe * 0.047),
    duplicates: Math.round(universe * 0.021),
    stale: Math.round(universe * 0.018),
    estimated,
    observedAt: NOW,
    freshness: "UNKNOWN",
  };
}
export class MockLeadDataClient implements LeadDataClient {
  async getOverview() {
    return overview;
  }
  async previewSegment(filters: LeadVaultFilters) {
    return result(filters, true);
  }
  async exactCount(filters: LeadVaultFilters) {
    return result(filters, false);
  }
  async getSample(_filters: LeadVaultFilters, limit = 20) {
    return rows.slice(0, Math.max(1, Math.min(limit, rows.length)));
  }
}
export const mockLeadDataClient = new MockLeadDataClient();
