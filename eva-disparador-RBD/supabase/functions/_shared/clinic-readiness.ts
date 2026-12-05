import * as mobmedical from "./mobmedical.ts";

export function approvedClinicReturnUrl(
  raw: string | undefined,
  publicOrigin?: string,
  requirePublicOrigin = false,
) {
  if (!raw?.trim()) return null;
  try {
    const url = new URL(raw.trim());
    const host = url.hostname.toLowerCase().replace(/\.$/, "");
    if (
      url.protocol !== "https:" ||
      url.username ||
      url.password ||
      url.hash ||
      host === "localhost" ||
      host.endsWith(".localhost") ||
      host === "local" ||
      host.endsWith(".local") ||
      /^\d{1,3}(?:\.\d{1,3}){3}$/.test(host) ||
      host.startsWith("[")
    )
      return null;
    if (publicOrigin && new URL(publicOrigin).origin !== url.origin) return null;
    if (requirePublicOrigin && !publicOrigin) return null;
    return url.toString();
  } catch {
    return null;
  }
}

export function approvedClinicProviderBaseUrl(value: string | null | undefined): boolean {
  if (!value?.trim()) return false;
  try {
    // Reuse the adapter's exact base-path and origin validation without reading
    // a credential or issuing a request. A session URL accepts more paths.
    mobmedical.getMedicalConfig(value, "readiness-validation-only");
    return true;
  } catch {
    return false;
  }
}

export async function evaluateClinicReadiness(
  snapshot: any,
  empresaId: string,
  credentialLookup: (
    agentId: string,
  ) => Promise<{ agentScopeValid: boolean; credentialConfigured: boolean }>,
) {
  const config = snapshot?.config;
  const productId = typeof snapshot?.productId === "string" ? snapshot.productId : null;
  const agentId = typeof config?.default_agent_id === "string" ? config.default_agent_id : null;
  const uuid = (value: string | null) =>
    Boolean(
      value &&
      /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value),
    );
  const configScopeValid = Boolean(
    uuid(empresaId) &&
    uuid(productId) &&
    config &&
    config.empresa_id === empresaId &&
    config.product_id === productId &&
    config.provider_key === "MOBIMEDICAL" &&
    uuid(agentId),
  );
  if (!configScopeValid || !agentId) {
    return { config, configScopeValid, agentScopeValid: false, credentialConfigured: false };
  }
  const result = await credentialLookup(agentId).catch(() => ({
    agentScopeValid: false,
    credentialConfigured: false,
  }));
  return { config, configScopeValid, ...result };
}
