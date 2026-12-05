/**
 * "Testar conexão" de Integrações → Anúncios: uma leitura simples por canal, sem enviar
 * conversão, mensagem, mudança de campanha ou cobrança. Só volta se a credencial autenticou,
 * o status HTTP e um código fixo; o corpo do provedor e o valor da credencial nunca saem.
 */
import { fetchAccessToken, GoogleAdsError, loadCredentials } from "./providers/google-ads.ts";
import { hmacSha256Hex } from "./providers/meta-ads.ts";
import type { ConnectionCheckState } from "./integration-connection-check.ts";

export const ADS_CHECK_CHANNELS = [
  "meta_ads",
  "google_ads",
  "conversions",
  "whatsapp_cloud",
] as const;
export type AdsCheckChannel = (typeof ADS_CHECK_CHANNELS)[number];

export type AdsCheckResult = {
  ok: boolean;
  provider: AdsCheckChannel;
  state: ConnectionCheckState;
  status: number | null;
  reason: string;
  checkedAt: string;
  externalEffects: false;
};

export type AdsCheckDeps = {
  env: (name: string) => string | undefined;
  fetch: (input: string, init: RequestInit) => Promise<Response>;
  /** Phone Number ID do número oficial da empresa (private.eva_whatsapp_official_numbers). */
  whatsappPhoneNumberId?: string | null;
  now?: () => Date;
  timeoutMs?: number;
};

type Outcome = { state: ConnectionCheckState; status: number | null; reason: string };

const GRAPH = "https://graph.facebook.com";
const GOOGLE_API = "https://googleads.googleapis.com";
const META_VERSION = /^v\d{1,2}\.\d$/;
const DIGITS = /^[0-9]{5,30}$/;

const notConfigured = (reason: string): Outcome => ({
  state: "not_configured",
  status: null,
  reason,
});
const verified = (status: number): Outcome => ({
  state: "verified",
  status,
  reason: "authenticated",
});

function statusOutcome(status: number, prefix: string): Outcome {
  if (status === 401 || status === 403)
    return { state: "error", status, reason: `${prefix}_credential_rejected` };
  // A Graph API responde 400 para token inválido (código 190) e id que não existe.
  if (status === 400) return { state: "error", status, reason: `${prefix}_credential_rejected` };
  if (status === 404) return { state: "error", status, reason: `${prefix}_not_found` };
  if (status === 429) return { state: "error", status, reason: `${prefix}_rate_limited` };
  if (status >= 500) return { state: "error", status, reason: `${prefix}_unavailable` };
  return { state: "error", status, reason: `${prefix}_unexpected_status` };
}

async function probe(
  deps: AdsCheckDeps,
  url: string,
  headers: Record<string, string>,
  prefix: string,
): Promise<Outcome> {
  let response: Response;
  try {
    response = await deps.fetch(url, {
      method: "GET",
      redirect: "error",
      headers: { accept: "application/json", ...headers },
      signal: AbortSignal.timeout(deps.timeoutMs ?? 10_000),
    });
  } catch {
    return { state: "error", status: null, reason: `${prefix}_unreachable` };
  }
  await response.body?.cancel().catch(() => undefined);
  return response.ok ? verified(response.status) : statusOutcome(response.status, prefix);
}

const read = (deps: AdsCheckDeps, name: string) => deps.env(name)?.trim() ?? "";

async function checkMetaAds(deps: AdsCheckDeps): Promise<Outcome> {
  // Mesma alternativa do provider: META_ADS_ACESS_TOKEN (nome criado errado em produção).
  const token = read(deps, "META_ADS_ACCESS_TOKEN") || read(deps, "META_ADS_ACESS_TOKEN");
  if (!token) return notConfigured("meta_ads_not_configured");
  const version = read(deps, "META_GRAPH_VERSION") || "v23.0";
  if (!META_VERSION.test(version)) return notConfigured("meta_ads_version_invalid");
  const url = new URL(`${GRAPH}/${version}/me/adaccounts`);
  url.searchParams.set("fields", "id");
  url.searchParams.set("limit", "1");
  const appSecret = read(deps, "META_ADS_APP_SECRET");
  if (appSecret) url.searchParams.set("appsecret_proof", await hmacSha256Hex(appSecret, token));
  return probe(deps, url.toString(), { Authorization: `Bearer ${token}` }, "meta_ads");
}

async function googleToken(deps: AdsCheckDeps): Promise<{ token: string } | Outcome> {
  let credentials;
  try {
    credentials = loadCredentials(deps.env);
  } catch {
    return notConfigured("google_ads_not_configured");
  }
  try {
    const token = await fetchAccessToken(credentials, { fetch: deps.fetch, sleep: async () => {} });
    return { token };
  } catch (error) {
    const code = error instanceof GoogleAdsError ? error.code : "";
    if (/timeout|unreachable/.test(code))
      return { state: "error", status: null, reason: "google_ads_unreachable" };
    return { state: "error", status: null, reason: "google_ads_credential_rejected" };
  }
}

async function checkGoogleAds(deps: AdsCheckDeps): Promise<Outcome> {
  const token = await googleToken(deps);
  if ("state" in token) return token;
  const credentials = loadCredentials(deps.env);
  return probe(
    deps,
    `${GOOGLE_API}/${credentials.apiVersion}/customers:listAccessibleCustomers`,
    { Authorization: `Bearer ${token.token}`, "developer-token": credentials.developerToken },
    "google_ads",
  );
}

/** Meta CAPI (lê o pixel) e Google (troca o refresh token): cada destino só se configurado. */
async function checkConversions(deps: AdsCheckDeps): Promise<Outcome> {
  const outcomes: Outcome[] = [];
  const pixel = read(deps, "META_CAPI_PIXEL_ID");
  const capiToken = read(deps, "META_CAPI_ACCESS_TOKEN");
  if (pixel && capiToken) {
    const version = read(deps, "META_CAPI_API_VERSION") || "v21.0";
    if (!DIGITS.test(pixel) || !META_VERSION.test(version))
      outcomes.push({ state: "error", status: null, reason: "conversions_meta_invalid" });
    else {
      const meta = await probe(
        deps,
        `${GRAPH}/${version}/${pixel}?fields=id`,
        { Authorization: `Bearer ${capiToken}` },
        "conversions_meta",
      );
      outcomes.push(meta);
    }
  }
  const hasGoogleAction = [
    "GOOGLE_ADS_CONVERSION_ACTION_LEAD",
    "GOOGLE_ADS_CONVERSION_ACTION_REGISTRATION",
    "GOOGLE_ADS_CONVERSION_ACTION_TRIAL",
    "GOOGLE_ADS_CONVERSION_ACTION_PURCHASE",
  ].some((name) => DIGITS.test(read(deps, name)));
  if (hasGoogleAction) {
    const token = await googleToken(deps);
    outcomes.push(
      "state" in token
        ? { ...token, reason: token.reason.replace(/^google_ads/, "conversions_google") }
        : verified(200),
    );
  }
  if (outcomes.length === 0) return notConfigured("conversions_not_configured");
  return outcomes.find((outcome) => outcome.state !== "verified") ?? outcomes[0];
}

async function checkWhatsAppCloud(deps: AdsCheckDeps): Promise<Outcome> {
  const token = read(deps, "WHATSAPP_CLOUD_ACCESS_TOKEN");
  if (!token) return notConfigured("whatsapp_cloud_not_configured");
  const phone = (deps.whatsappPhoneNumberId ?? "").trim();
  if (!DIGITS.test(phone)) return notConfigured("whatsapp_cloud_number_missing");
  const version = read(deps, "WHATSAPP_CLOUD_GRAPH_VERSION") || "v23.0";
  if (!META_VERSION.test(version)) return notConfigured("whatsapp_cloud_version_invalid");
  return probe(
    deps,
    `${GRAPH}/${version}/${phone}?fields=id`,
    { Authorization: `Bearer ${token}` },
    "whatsapp_cloud",
  );
}

export async function runAdsConnectionCheck(
  channel: AdsCheckChannel,
  deps: AdsCheckDeps,
): Promise<AdsCheckResult> {
  const checkedAt = (deps.now?.() ?? new Date()).toISOString();
  const outcome =
    channel === "meta_ads"
      ? await checkMetaAds(deps)
      : channel === "google_ads"
        ? await checkGoogleAds(deps)
        : channel === "conversions"
          ? await checkConversions(deps)
          : await checkWhatsAppCloud(deps);
  return {
    ok: outcome.state === "verified",
    provider: channel,
    ...outcome,
    checkedAt,
    externalEffects: false,
  };
}
