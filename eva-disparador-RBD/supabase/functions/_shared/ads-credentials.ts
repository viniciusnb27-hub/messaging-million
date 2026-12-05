/**
 * Credenciais de anúncios e do WhatsApp oficial: primeiro o valor que a Diretoria salvou em
 * Integrações → Anúncios (Supabase Vault, RPC eva_ads_credentials_runtime, só service_role);
 * sem valor salvo, a env var de sempre (Function secret). O valor nunca é logado nem devolvido.
 *
 * Sem SUPABASE_URL/SUPABASE_SERVICE_ROLE_KEY (testes, script local) ou com a RPC fora do ar,
 * vale só a env var: o comportamento antigo continua sendo o piso.
 */
export type EnvReader = (name: string) => string | undefined;
export type CredentialSource = "vault" | "env" | "missing";
export type FetchLike = (input: string, init: RequestInit) => Promise<Response>;

/** Nomes por canal; espelho de private.eva_ads_credential_catalog() na migration 20261026900000. */
export const ADS_CREDENTIAL_NAMES = {
  meta_ads: ["META_ADS_ACCESS_TOKEN", "META_ADS_AD_ACCOUNT_ID", "META_ADS_APP_SECRET"],
  google_ads: [
    "GOOGLE_ADS_DEVELOPER_TOKEN",
    "GOOGLE_ADS_CUSTOMER_ID",
    "GOOGLE_ADS_CLIENT_ID",
    "GOOGLE_ADS_CLIENT_SECRET",
    "GOOGLE_ADS_REFRESH_TOKEN",
    "GOOGLE_ADS_LOGIN_CUSTOMER_ID",
  ],
  conversions: [
    "META_CAPI_PIXEL_ID",
    "META_CAPI_ACCESS_TOKEN",
    "META_CAPI_TEST_EVENT_CODE",
    "GOOGLE_ADS_CONVERSION_ACTION_LEAD",
    "GOOGLE_ADS_CONVERSION_ACTION_REGISTRATION",
    "GOOGLE_ADS_CONVERSION_ACTION_TRIAL",
    "GOOGLE_ADS_CONVERSION_ACTION_PURCHASE",
  ],
  whatsapp_cloud: [
    "WHATSAPP_CLOUD_ACCESS_TOKEN",
    "WHATSAPP_CLOUD_APP_SECRET",
    "WHATSAPP_CLOUD_VERIFY_TOKEN",
  ],
} as const;
export type AdsChannel = keyof typeof ADS_CREDENTIAL_NAMES;

const ALL_NAMES = new Set<string>(Object.values(ADS_CREDENTIAL_NAMES).flat());
const CACHE_MS = 60_000;
const TIMEOUT_MS = 5_000;
const cache = new Map<string, { at: number; values: Record<string, string> }>();

function denoEnv(name: string): string | undefined {
  const runtime = globalThis as {
    Deno?: { env?: { get?: (key: string) => string | undefined } };
    process?: { env?: Record<string, string | undefined> };
  };
  return runtime.Deno?.env?.get?.(name) ?? runtime.process?.env?.[name];
}

/** Lê os valores salvos (com cache curto). Qualquer falha devolve {} e o chamador usa a env. */
export async function fetchSavedCredentials(opts: {
  empresaId: string | null;
  names: readonly string[];
  env?: EnvReader;
  fetch?: FetchLike;
  now?: () => number;
}): Promise<Record<string, string>> {
  const env = opts.env ?? denoEnv;
  const url = env("SUPABASE_URL")?.trim();
  const key = env("SUPABASE_SERVICE_ROLE_KEY")?.trim();
  const names = [...new Set(opts.names)].filter((name) => ALL_NAMES.has(name)).sort();
  if (!url || !key || names.length === 0) return {};
  const now = opts.now?.() ?? Date.now();
  const cacheKey = `${opts.empresaId ?? "*"}:${names.join(",")}`;
  const hit = cache.get(cacheKey);
  if (hit && now - hit.at < CACHE_MS) return hit.values;
  try {
    const response = await (opts.fetch ?? fetch)(
      `${url.replace(/\/+$/, "")}/rest/v1/rpc/eva_ads_credentials_runtime`,
      {
        method: "POST",
        headers: {
          apikey: key,
          Authorization: `Bearer ${key}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({ p_empresa_id: opts.empresaId, p_names: names }),
        signal: AbortSignal.timeout(TIMEOUT_MS),
      },
    );
    if (!response.ok) {
      await response.body?.cancel().catch(() => undefined);
      return {};
    }
    const body = (await response.json()) as unknown;
    const values: Record<string, string> = {};
    if (body && typeof body === "object" && !Array.isArray(body)) {
      for (const [name, value] of Object.entries(body as Record<string, unknown>)) {
        if (ALL_NAMES.has(name) && typeof value === "string" && value.trim())
          values[name] = value.trim();
      }
    }
    cache.set(cacheKey, { at: now, values });
    return values;
  } catch {
    return {};
  }
}

/**
 * Leitor de env para os adaptadores: valor salvo na tela, senão a env var. `sources` diz de
 * onde veio cada nome (para o "Testar conexão"), nunca o valor.
 */
export async function adsEnv(opts: {
  empresaId: string | null;
  names: readonly string[];
  env?: EnvReader;
  fetch?: FetchLike;
  now?: () => number;
}): Promise<{ env: EnvReader; sources: Record<string, CredentialSource> }> {
  const base = opts.env ?? denoEnv;
  const saved = await fetchSavedCredentials(opts);
  const env: EnvReader = (name) => saved[name] ?? base(name);
  const sources: Record<string, CredentialSource> = {};
  for (const name of opts.names) {
    sources[name] = saved[name] ? "vault" : base(name)?.trim() ? "env" : "missing";
  }
  return { env, sources };
}

/** Só para testes: limpa o cache entre casos. */
export function clearAdsCredentialCache() {
  cache.clear();
}
