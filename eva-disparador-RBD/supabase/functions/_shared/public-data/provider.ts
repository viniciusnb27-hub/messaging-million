export type PublicDataCapability =
  | "company.cnpj.lookup"
  | "postal.cep.lookup_v2"
  | "calendar.holidays"
  | "banking.banks"
  | "banking.pix_participants"
  | "geo.ddd"
  | "economic.rates"
  | "economic.fx";
export type ProviderMode = "LIVE_READ" | "CACHE_ONLY" | "DISABLED";
export type SourceClass =
  | "YATTA_INTERNAL_AUTHORITATIVE"
  | "TRUSTED_EXTERNAL_REFERENCE"
  | "USER_SUPPLIED"
  | "DERIVED";

export interface ProviderRequest {
  capability: PublicDataCapability;
  input: Record<string, unknown>;
  traceId: string;
  mode: ProviderMode;
}
export interface ProviderResult {
  value: Record<string, unknown> | unknown[] | null;
  provider: string;
  endpoint: string | null;
  observedAt: string | null;
  sourceClass: SourceClass;
  warnings: string[];
  status: number;
}
export interface PublicDataProvider {
  id: string;
  capabilities: PublicDataCapability[];
  health(): Promise<Record<string, unknown>>;
  execute(request: ProviderRequest): Promise<ProviderResult>;
}

export const SOURCE_TRUST_REGISTRY = Object.freeze({
  company_cnpj: {
    primary: "YATTA_COFRE_CNPJ",
    primaryClass: "YATTA_INTERNAL_AUTHORITATIVE" as SourceClass,
    secondary: ["BRASILAPI"],
    externalWinsSilently: false,
  },
  brasilapi: {
    class: "TRUSTED_EXTERNAL_REFERENCE" as SourceClass,
    credentialsRequired: false,
    browserAccessible: false,
  },
});

export const MCP_TRUSTED_DATA_TOOLS = Object.freeze({
  lookup_company: {
    capability: "company.cnpj.lookup" as PublicDataCapability,
    primaryAuthority: "YATTA_COFRE_CNPJ",
    readOnly: true,
    provenanceRequired: true,
    providerSpecific: false,
  },
  lookup_postal_code: {
    capability: "postal.cep.lookup_v2" as PublicDataCapability,
    readOnly: true,
    provenanceRequired: true,
    providerSpecific: false,
  },
  get_business_calendar: {
    capability: "calendar.holidays" as PublicDataCapability,
    readOnly: true,
    provenanceRequired: true,
    providerSpecific: false,
  },
  lookup_bank: {
    capability: "banking.banks" as PublicDataCapability,
    readOnly: true,
    provenanceRequired: true,
    providerSpecific: false,
  },
  get_economic_context: {
    capability: "economic.rates" as PublicDataCapability,
    readOnly: true,
    provenanceRequired: true,
    providerSpecific: false,
  },
});

export const BRASILAPI_ENDPOINTS: Record<string, string> = Object.freeze({
  "postal.cep.lookup_v2": "/api/cep/{cep}",
  "calendar.holidays": "/api/feriados/v1/{year}",
  "banking.banks": "/api/banks/v1",
  "banking.pix_participants": "/api/banks/v1",
  "geo.ddd": "/api/ddd/v1/{ddd}",
  "economic.rates": "/api/taxas/v1",
  "economic.fx": "/api/cambio/v1/cotacao/{currency}/{date}",
  "company.cnpj.lookup": "/api/cnpj/v1/{cnpj}",
});

export function assertFixedEndpoint(
  capability: PublicDataCapability,
  input: Record<string, unknown>,
): string {
  const template = BRASILAPI_ENDPOINTS[capability];
  if (!template) throw new Error("unsupported_capability");
  if (Object.keys(input).some((key) => key === "url" || key === "endpoint" || key === "base_url"))
    throw new Error("arbitrary_url_forbidden");
  const endpoint = template
    .replace("{cep}", String(input.cep ?? ""))
    .replace("{ddd}", String(input.ddd ?? ""))
    .replace("{year}", String(input.year ?? ""))
    .replace("{cnpj}", String(input.cnpj ?? ""))
    .replace("{currency}", String(input.currency ?? ""))
    .replace("{date}", String(input.date ?? ""));
  if (endpoint.includes("undefined") || endpoint.includes("null") || endpoint.endsWith("/"))
    throw new Error("invalid_provider_input");
  return endpoint;
}
