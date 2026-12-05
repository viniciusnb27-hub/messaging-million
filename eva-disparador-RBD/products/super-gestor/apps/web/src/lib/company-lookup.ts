import { gestorFunction } from "./edge-functions";
import { supabase } from "./supabase";

export interface CompanyLookupData {
  cnpj?: string;
  legal_name?: string;
  trade_name?: string;
  registration_status?: string;
  opened_at?: string;
  legal_nature?: string;
  size?: string;
  primary_activity?: unknown;
  address?: Record<string, unknown>;
  tax?: Record<string, unknown>;
  secondary_activities?: unknown[];
  [key: string]: unknown;
}

export interface CompanyLookupMetadata {
  authority?: string;
  provider?: string;
  evidence_id?: string;
  freshness?: string;
  freshness_class?: string;
  retrieved_at?: string;
  cache_status?: string;
  warnings?: string[];
  conflicts?: unknown[];
  provenance?: unknown;
  [key: string]: unknown;
}

export interface CompanyLookupResult {
  data: CompanyLookupData;
  metadata: CompanyLookupMetadata;
}

export async function lookupCompanyByCnpj(
  tenantSlug: string,
  cnpj: string,
  propertyMode: "NEW" | "EXISTING",
): Promise<CompanyLookupResult> {
  const invocation = (await supabase.functions.invoke<CompanyLookupResult>(
    gestorFunction("company-lookup"),
    {
      body: { tenantSlug, cnpj, propertyMode },
    },
  )) as unknown as {
    data: CompanyLookupResult | null;
    error: { context?: Response } | null;
  };
  const { data, error } = invocation;

  if (error) {
    const context = error.context;
    const payload = context
      ? ((await context
          .clone()
          .json()
          .catch(() => null)) as { error?: { message?: unknown } } | null)
      : null;
    const message = payload?.error?.message;
    throw new Error(
      typeof message === "string"
        ? message
        : "A consulta de CNPJ não está disponível para este tenant.",
    );
  }

  const result = data as Partial<CompanyLookupResult> | null;
  if (!result?.data || typeof result.data !== "object") {
    throw new Error("A integração retornou uma resposta inválida.");
  }

  return {
    data: result.data,
    metadata: result.metadata ?? {},
  };
}
