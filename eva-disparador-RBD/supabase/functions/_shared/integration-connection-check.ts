/**
 * Read-only connection checks for the integrations kept for the 19/10 launch.
 * Each probe is one GET that lists configuration (never a send, purchase,
 * patient write or charge). The provider body is never returned: only whether
 * the credential authenticated, the HTTP status and a fixed reason code.
 * Asaas keeps its own function (asaas-connection-check).
 */
export const CONNECTION_CHECK_PROVIDERS = ["uazapi", "salvy", "lsx", "resend"] as const;
export type ConnectionCheckProvider = (typeof CONNECTION_CHECK_PROVIDERS)[number];

export type ConnectionCheckState = "verified" | "error" | "not_configured";
export type ConnectionCheckResult = {
  ok: boolean;
  provider: ConnectionCheckProvider;
  state: ConnectionCheckState;
  status: number | null;
  reason: string;
  checkedAt: string;
  externalEffects: false;
};

export type ConnectionCheckDeps = {
  env: (name: string) => string | undefined;
  fetch: (input: string, init: RequestInit) => Promise<Response>;
  /** eva_clinic_product_config.base_url of the selected company (LSX only). */
  clinicBaseUrl?: string | null;
  now?: () => Date;
  timeoutMs?: number;
};

type Probe = { url: string; headers: Record<string, string> } | { notConfigured: string };

const SALVY_ACCOUNTS_URL = "https://api.salvy.com.br/api/v2/virtual-phone-accounts";
const RESEND_DOMAINS_URL = "https://api.resend.com/domains";
const LSX_ORIGINS = new Set([
  "https://portal.mobimedical.com.br",
  "https://mobimedicaltelemedicina.lsxmedical.com",
]);

/** Accepts only a plain https origin (optionally with /api/clinic for LSX). */
export function safeHttpsOrigin(value: string | null | undefined, allowClinicPath = false) {
  let parsed: URL;
  try {
    parsed = new URL(String(value ?? "").trim());
  } catch {
    return null;
  }
  const path = parsed.pathname.replace(/\/+$/, "") || "/";
  if (
    parsed.protocol !== "https:" ||
    parsed.username ||
    parsed.password ||
    parsed.search ||
    parsed.hash ||
    !parsed.hostname.includes(".") ||
    /^\d{1,3}(?:\.\d{1,3}){3}$/.test(parsed.hostname) ||
    !(path === "/" || (allowClinicPath && /^\/api\/clinic$/i.test(path)))
  )
    return null;
  return parsed.origin;
}

export function buildConnectionProbe(
  provider: ConnectionCheckProvider,
  deps: Pick<ConnectionCheckDeps, "env" | "clinicBaseUrl">,
): Probe {
  const secret = (name: string) => deps.env(name)?.trim() ?? "";
  switch (provider) {
    case "uazapi": {
      const origin = safeHttpsOrigin(deps.env("UAZAPI_URL"));
      const token = secret("UAZAPI_ADMIN_TOKEN");
      if (!origin || !token) return { notConfigured: "uazapi_not_configured" };
      return { url: `${origin}/instance/all`, headers: { admintoken: token } };
    }
    case "salvy": {
      const token = secret("SALVY_API_TOKEN");
      if (!token) return { notConfigured: "salvy_not_configured" };
      return { url: SALVY_ACCOUNTS_URL, headers: { Authorization: `Bearer ${token}` } };
    }
    case "lsx": {
      const origin = safeHttpsOrigin(deps.clinicBaseUrl, true);
      const token = secret("MEDICAL_API_TOKEN");
      if (!origin || !LSX_ORIGINS.has(origin) || !token)
        return { notConfigured: "lsx_not_configured" };
      // Catalogue of specialties: no patient, consultation or payment data.
      return {
        url: `${origin}/api/clinic/scheduling/specialties/`,
        headers: { Authorization: `Bearer ${token}` },
      };
    }
    case "resend": {
      const token = secret("RESEND_API_KEY");
      if (!token) return { notConfigured: "resend_not_configured" };
      return { url: RESEND_DOMAINS_URL, headers: { Authorization: `Bearer ${token}` } };
    }
  }
}

/** Resend answers 401 restricted_api_key to a valid send-only key. */
async function resendSendOnlyKey(response: Response): Promise<boolean> {
  if (response.status !== 401) return false;
  try {
    const text = await response.text();
    if (text.length > 2048) return false;
    const body = JSON.parse(text) as { name?: unknown };
    return body?.name === "restricted_api_key";
  } catch {
    return false;
  }
}

export async function runConnectionCheck(
  provider: ConnectionCheckProvider,
  deps: ConnectionCheckDeps,
): Promise<ConnectionCheckResult> {
  const checkedAt = (deps.now?.() ?? new Date()).toISOString();
  const result = (state: ConnectionCheckState, status: number | null, reason: string) => ({
    ok: state === "verified",
    provider,
    state,
    status,
    reason,
    checkedAt,
    externalEffects: false as const,
  });
  const probe = buildConnectionProbe(provider, deps);
  if ("notConfigured" in probe) return result("not_configured", null, probe.notConfigured);

  let response: Response;
  try {
    response = await deps.fetch(probe.url, {
      method: "GET",
      redirect: "error",
      headers: { accept: "application/json", ...probe.headers },
      signal: AbortSignal.timeout(deps.timeoutMs ?? 10_000),
    });
  } catch {
    return result("error", null, "provider_unreachable");
  }
  if (response.ok) {
    await response.body?.cancel().catch(() => undefined);
    return result("verified", response.status, "authenticated");
  }
  if (provider === "resend" && (await resendSendOnlyKey(response)))
    return result("verified", response.status, "authenticated_send_only_key");
  await response.body?.cancel().catch(() => undefined);
  if (response.status === 401 || response.status === 403)
    return result("error", response.status, "credential_rejected");
  if (response.status === 429) return result("error", response.status, "provider_rate_limited");
  if (response.status >= 500) return result("error", response.status, "provider_unavailable");
  return result("error", response.status, "provider_unexpected_status");
}
