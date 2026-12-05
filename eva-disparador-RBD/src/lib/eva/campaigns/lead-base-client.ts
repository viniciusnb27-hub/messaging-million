import { supabase } from "@/integrations/supabase/client";
import type { BaseFunnelRow, BaseRegionRow } from "@/lib/eva/lead-vault/base-panel";
import type {
  LeadBaseBonus,
  LeadBaseConfig,
  LeadBaseRegionBy,
  LeadBaseSegment,
  LeadBaseSegments,
  LeadBaseImportResult,
  LeadBaseRule,
  LeadBaseStats,
  LeadBaseTarget,
} from "@/lib/eva/lead-vault/server-runtime";
import {
  BASE_IMPORT_BATCH_SIZE,
  chunkRows,
  type BaseImportRow,
} from "@/lib/eva/lead-vault/base-import-mapping";

/**
 * Cartão "Base de Leads" em Integrações: painel e importador de planilha.
 * O navegador só pede; o servidor confere a Diretoria e fala com o Cofre. Nunca volta telefone.
 */
const PATH = "/api/lead-data/v1/base";

export type BasePanelResponse = {
  enabled: boolean;
  stats: (LeadBaseStats & { ifoodBaseDate?: string | null; lastUpdatedAt?: string | null }) | null;
  funnel: BaseFunnelRow[];
};

export class BaseClientError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
  ) {
    super(code);
  }
}

async function post(body: Record<string, unknown>, fetchImpl: typeof fetch = fetch) {
  const { data } = await supabase.auth.getSession();
  const token = data.session?.access_token;
  if (!token) throw new BaseClientError(401, "unauthorized");
  const response = await fetchImpl(PATH, {
    method: "POST",
    credentials: "same-origin",
    headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
    body: JSON.stringify(body),
  });
  const payload = (await response.json().catch(() => null)) as Record<string, unknown> | null;
  if (!response.ok)
    throw new BaseClientError(
      response.status,
      typeof payload?.error === "string" ? payload.error : "base_leads_failed",
    );
  return payload ?? {};
}

export async function fetchBasePanel(empresaId: string): Promise<BasePanelResponse> {
  return (await post({ action: "stats", empresaId })) as unknown as BasePanelResponse;
}

export type BaseRegionsResponse = { product: string; by: LeadBaseRegionBy; rows: BaseRegionRow[] };

export async function fetchBaseRegions(
  empresaId: string,
  product: string,
  by: LeadBaseRegionBy,
): Promise<BaseRegionsResponse> {
  return (await post({
    action: "regions",
    empresaId,
    product,
    by,
  })) as unknown as BaseRegionsResponse;
}

export async function fetchBaseConfig(empresaId: string, product: string): Promise<LeadBaseConfig> {
  return (await post({ action: "config", empresaId, product })) as unknown as LeadBaseConfig;
}

export async function saveBaseConfig(input: {
  empresaId: string;
  product: string;
  rules: LeadBaseRule[];
  targets: LeadBaseTarget[];
}): Promise<{ saved: boolean; rules: number; targets: number }> {
  return (await post({ action: "save_config", ...input })) as unknown as {
    saved: boolean;
    rules: number;
    targets: number;
  };
}

export async function fetchBaseSegments(
  empresaId: string,
  product: string,
): Promise<LeadBaseSegments> {
  return (await post({ action: "segments", empresaId, product })) as unknown as LeadBaseSegments;
}

export async function saveBaseSegments(input: {
  empresaId: string;
  product: string;
  segments: LeadBaseSegment[];
  bonus: LeadBaseBonus;
}): Promise<{ saved: boolean; segments: number }> {
  return (await post({ action: "save_segments", ...input })) as unknown as {
    saved: boolean;
    segments: number;
  };
}

export type BaseImportProgress = { sent: number; total: number };
export type BaseImportSummary = {
  received: number;
  inserted: number;
  merged: number;
  rejected: Record<string, number>;
};

/** Envia a planilha em lotes de 200 e soma as contagens. Para no primeiro erro. */
export async function importBaseRows(input: {
  empresaId: string;
  lote: string;
  rows: BaseImportRow[];
  onProgress?: (progress: BaseImportProgress) => void;
}): Promise<BaseImportSummary> {
  const total: BaseImportSummary = { received: 0, inserted: 0, merged: 0, rejected: {} };
  let sent = 0;
  for (const batch of chunkRows(input.rows, BASE_IMPORT_BATCH_SIZE)) {
    const result = (await post({
      action: "import",
      empresaId: input.empresaId,
      lote: input.lote,
      rows: batch,
    })) as unknown as LeadBaseImportResult;
    total.received += result.received;
    total.inserted += result.inserted;
    total.merged += result.merged;
    for (const [reason, n] of Object.entries(result.rejected ?? {}))
      total.rejected[reason] = (total.rejected[reason] ?? 0) + n;
    sent += batch.length;
    input.onProgress?.({ sent, total: input.rows.length });
  }
  return total;
}

export function describeBaseError(error: unknown): string {
  const code = error instanceof BaseClientError ? error.code : "";
  if (code === "not_enabled") return "A Base de Leads ainda não está ligada neste ambiente.";
  if (code === "forbidden" || code === "unauthorized") return "Só a Diretoria usa a Base de Leads.";
  if (code === "lead_data_unavailable")
    return "A Base de Leads não respondeu agora. Tente de novo.";
  return "Não foi possível completar agora. Tente de novo.";
}
