import { mockLeadDataClient } from "./mock-client";
import { HttpLeadDataClient, type LeadVaultTransport } from "./http-client";
import { isLeadDataUnavailable } from "./same-origin-transport";
import type { LeadDataClient, LeadVaultDataMode } from "./types";
export type LeadDataClientResolution = {
  client: LeadDataClient;
  mode: LeadVaultDataMode;
  tenantId: string | null;
  empresaId: string | null;
  reason: string;
};
export function resolveLeadDataClient(context?: {
  tenantId?: string;
  empresaId?: string;
  ownerCLevel?: boolean;
  transport?: LeadVaultTransport;
}): LeadDataClientResolution {
  const configuredMode = String(import.meta.env.VITE_LEAD_VAULT_DATA_MODE || "DEMO").trim();
  // This is a separate, explicit browser opt-in. A deployed server-side
  // provider must never change the UI away from its safe DEMO client merely
  // because a mode value was supplied at build time.
  const browserReadOnlyEnabled =
    String(import.meta.env.VITE_LEAD_VAULT_READ_ONLY_ENABLED || "false").trim() === "true";
  const mode: LeadVaultDataMode = ["DEMO", "LEGACY", "SHADOW", "NODE_PRIMARY"].includes(
    configuredMode,
  )
    ? (configuredMode as LeadVaultDataMode)
    : "DEMO";
  if (mode !== "NODE_PRIMARY" || !browserReadOnlyEnabled)
    return {
      client: mockLeadDataClient,
      mode: "DEMO",
      tenantId: context?.tenantId ?? null,
      empresaId: context?.empresaId ?? null,
      reason: mode === "DEMO" ? "demo_mode" : "read_only_browser_flag_disabled",
    };
  if (
    !context?.tenantId ||
    !context.empresaId ||
    context.ownerCLevel !== true ||
    !context.transport
  )
    return {
      client: mockLeadDataClient,
      mode: "DEMO",
      tenantId: null,
      empresaId: null,
      reason: "context_or_capability_unavailable",
    };
  const primary = new HttpLeadDataClient(context.tenantId, context.empresaId, context.transport);
  const fallbackOnUnavailable = <T>(read: () => Promise<T>, demo: () => Promise<T>) =>
    read().catch((error: unknown) => {
      if (isLeadDataUnavailable(error)) return demo();
      throw error;
    });
  return {
    client: {
      getOverview: () =>
        fallbackOnUnavailable(
          () => primary.getOverview(),
          () => mockLeadDataClient.getOverview(),
        ),
      previewSegment: (filters) =>
        fallbackOnUnavailable(
          () => primary.previewSegment(filters),
          () => mockLeadDataClient.previewSegment(filters),
        ),
      exactCount: (filters) =>
        fallbackOnUnavailable(
          () => primary.exactCount(filters),
          () => mockLeadDataClient.exactCount(filters),
        ),
      getSample: (filters, limit) =>
        fallbackOnUnavailable(
          () => primary.getSample(filters, limit),
          () => mockLeadDataClient.getSample(filters, limit),
        ),
    },
    mode,
    tenantId: context.tenantId,
    empresaId: context.empresaId,
    reason: "authorized_transport",
  };
}
