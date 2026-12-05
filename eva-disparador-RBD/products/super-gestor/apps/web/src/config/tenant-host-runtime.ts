import type { TenantConfig } from "@yatta/tenant-config";
import { parseTenantConfig } from "@yatta/tenant-config";

/** Resposta de `gestor.get_tenant_runtime(p_host)`; null = host desconhecido ou tenant desligado. */
export interface TenantRuntimeRow {
  tenant_slug: string;
  vertical: string;
  brand: {
    name: string;
    logo_url?: string | null;
    primary_color: string;
    secondary_color: string;
  };
  modules: string[];
  support?: { email?: string | null; whatsapp?: string | null } | null;
}

export type TenantRuntimeRpc = (host: string) => Promise<TenantRuntimeRow | null>;

export type HostResolution =
  | { status: "ok"; source: "runtime" | "static"; tenant: TenantConfig }
  | { status: "not_found" }
  | { status: "error"; message: string };

const OFF_COLOR = "#ffffff";

/** Monta um TenantConfig só com o que a RPC pública entrega; o resto nasce desligado. */
export function tenantFromRuntimeRow(row: TenantRuntimeRow, host: string): TenantConfig {
  const off = { mode: "FAKE", enabled: false } as const;
  const support = row.support ?? {};
  return parseTenantConfig({
    schemaVersion: 1,
    slug: row.tenant_slug,
    product: {
      code: "YATTA_GESTOR_NEGOCIOS",
      planCode: "RUNTIME",
      verticalTemplateCode: row.vertical,
      releaseChannel: "stable",
    },
    organization: {
      legalName: row.brand.name.length >= 3 ? row.brand.name : `${row.brand.name} —`,
      tradeName: row.brand.name,
    },
    units: [{ code: "principal", name: "Principal" }],
    branding: {
      productName: row.brand.name,
      shortName: row.brand.name,
      ...(row.brand.logo_url ? { logoUrl: row.brand.logo_url } : {}),
      primaryColor: row.brand.primary_color,
      secondaryColor: row.brand.secondary_color,
      accentColor: row.brand.secondary_color,
      backgroundColor: OFF_COLOR,
      ...(support.email ? { supportEmail: support.email } : {}),
      ...(support.whatsapp ? { supportPhone: support.whatsapp } : {}),
    },
    domains: [{ hostname: host, kind: "APP", primary: true }],
    modules: row.modules,
    integrations: { eva: off, paglog: off, asaas: off, mobimedical: off, signature: off },
    businessConfig: {
      productionSalesBlocked: true,
      pricingApproved: false,
      splitApproved: false,
      commissionApproved: false,
      legalDocumentsApproved: false,
      migrationApproved: false,
    },
  });
}

export interface ResolveHostOptions {
  rpc: TenantRuntimeRpc;
  /** Perfil estático do bundle; só é usado quando a flag de fallback está ligada. */
  staticFallback?: () => TenantConfig | undefined;
}

export async function resolveTenantByHost(
  host: string,
  { rpc, staticFallback }: ResolveHostOptions,
): Promise<HostResolution> {
  const normalized = host.trim().toLowerCase();
  const fallback = (failure: HostResolution): HostResolution => {
    const tenant = staticFallback?.();
    return tenant ? { status: "ok", source: "static", tenant } : failure;
  };
  try {
    const row = await rpc(normalized);
    if (!row) return fallback({ status: "not_found" });
    return { status: "ok", source: "runtime", tenant: tenantFromRuntimeRow(row, normalized) };
  } catch (error) {
    return fallback({
      status: "error",
      message: error instanceof Error ? error.message : "Falha ao resolver o cliente",
    });
  }
}
