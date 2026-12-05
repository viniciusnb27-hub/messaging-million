// Real conversions back to the ad platforms (20261026320000): Meta Conversions API and Google Ads
// offline click conversions. Each milestone queued in private.eva_ads_conversion_jobs (Lead,
// CompleteRegistration, StartTrial, Purchase, ClienteAtivo) is claimed with phone/e-mail already SHA-256 hashed
// by the database; no clear personal data ever reaches this module.
// Pure library (no Deno globals) so vitest can drive it with fakes.

export const DESTINATIONS = ["META", "GOOGLE"] as const;
export type Destination = (typeof DESTINATIONS)[number];
export const CONVERSIONS = [
  "Lead",
  "CompleteRegistration",
  "StartTrial",
  "Purchase",
  "ClienteAtivo",
] as const;

/** Meta event name per milestone; ClienteAtivo goes as the standard Subscribe event. */
export const META_EVENT_NAME: Record<(typeof CONVERSIONS)[number], string> = {
  Lead: "Lead",
  CompleteRegistration: "CompleteRegistration",
  StartTrial: "StartTrial",
  Purchase: "Purchase",
  ClienteAtivo: "Subscribe",
};
export type Conversion = (typeof CONVERSIONS)[number];

type RpcClient = {
  rpc(name: string, args?: Record<string, unknown>): Promise<{ data: unknown; error: unknown }>;
};
export type FetchLike = (
  url: string,
  init: { method: string; headers: Record<string, string>; body: string },
) => Promise<{ status: number; json(): Promise<unknown> }>;

export type MetaConfig = {
  pixelId: string;
  accessToken: string;
  apiVersion: string;
  testEventCode?: string;
};
export type GoogleConfig = {
  developerToken: string;
  clientId: string;
  clientSecret: string;
  refreshToken: string;
  customerId: string;
  loginCustomerId?: string;
  apiVersion: string;
  conversionActions: Partial<Record<Conversion, string>>;
};
export type AdsConversionsConfig = { meta?: MetaConfig; google?: GoogleConfig };

/** Env names only; the owner creates the values (docs/operations/conversoes-anuncios.md). */
export const ENV = {
  metaPixelId: "META_CAPI_PIXEL_ID",
  metaAccessToken: "META_CAPI_ACCESS_TOKEN",
  metaApiVersion: "META_CAPI_API_VERSION",
  metaTestEventCode: "META_CAPI_TEST_EVENT_CODE",
  googleDeveloperToken: "GOOGLE_ADS_DEVELOPER_TOKEN",
  googleClientId: "GOOGLE_ADS_CLIENT_ID",
  googleClientSecret: "GOOGLE_ADS_CLIENT_SECRET",
  googleRefreshToken: "GOOGLE_ADS_REFRESH_TOKEN",
  googleCustomerId: "GOOGLE_ADS_CUSTOMER_ID",
  googleLoginCustomerId: "GOOGLE_ADS_LOGIN_CUSTOMER_ID",
  googleApiVersion: "GOOGLE_ADS_API_VERSION",
  googleActionLead: "GOOGLE_ADS_CONVERSION_ACTION_LEAD",
  googleActionRegistration: "GOOGLE_ADS_CONVERSION_ACTION_REGISTRATION",
  googleActionTrial: "GOOGLE_ADS_CONVERSION_ACTION_TRIAL",
  googleActionPurchase: "GOOGLE_ADS_CONVERSION_ACTION_PURCHASE",
  googleActionActive: "GOOGLE_ADS_CONVERSION_ACTION_ACTIVE",
} as const;

const DIGITS = /^[0-9]{5,20}$/;
const CUSTOMER = /^[0-9]{10}$/;
const VERSION_META = /^v[0-9]{2}\.[0-9]$/;
const VERSION_GOOGLE = /^v[0-9]{2}$/;

/**
 * Builds the config from env; a destination with any required value missing or malformed is
 * left out, so its jobs are never claimed. Never returns or logs a secret value.
 */
export function configFromEnv(get: (name: string) => string | undefined): AdsConversionsConfig {
  const v = (name: string) => (get(name) ?? "").trim();
  const config: AdsConversionsConfig = {};
  const pixelId = v(ENV.metaPixelId);
  const accessToken = v(ENV.metaAccessToken);
  const metaVersion = v(ENV.metaApiVersion) || "v21.0";
  if (DIGITS.test(pixelId) && accessToken.length >= 20 && VERSION_META.test(metaVersion)) {
    config.meta = { pixelId, accessToken, apiVersion: metaVersion };
    const test = v(ENV.metaTestEventCode);
    if (/^[A-Za-z0-9]{3,40}$/.test(test)) config.meta.testEventCode = test;
  }
  const customerId = v(ENV.googleCustomerId).replace(/-/g, "");
  const loginCustomerId = v(ENV.googleLoginCustomerId).replace(/-/g, "");
  const googleVersion = v(ENV.googleApiVersion) || "v21";
  const actions: Partial<Record<Conversion, string>> = {};
  const action = (conversion: Conversion, name: string) => {
    const id = v(name);
    if (DIGITS.test(id)) actions[conversion] = id;
  };
  action("Lead", ENV.googleActionLead);
  action("CompleteRegistration", ENV.googleActionRegistration);
  action("StartTrial", ENV.googleActionTrial);
  action("Purchase", ENV.googleActionPurchase);
  action("ClienteAtivo", ENV.googleActionActive);
  const google = {
    developerToken: v(ENV.googleDeveloperToken),
    clientId: v(ENV.googleClientId),
    clientSecret: v(ENV.googleClientSecret),
    refreshToken: v(ENV.googleRefreshToken),
  };
  if (
    Object.values(google).every((value) => value.length >= 10) &&
    CUSTOMER.test(customerId) &&
    VERSION_GOOGLE.test(googleVersion) &&
    Object.keys(actions).length > 0
  ) {
    config.google = {
      ...google,
      customerId,
      apiVersion: googleVersion,
      conversionActions: actions,
      ...(CUSTOMER.test(loginCustomerId) ? { loginCustomerId } : {}),
    };
  }
  return config;
}

export function configuredDestinations(config: AdsConversionsConfig): Destination[] {
  return DESTINATIONS.filter((d) => (d === "META" ? !!config.meta : !!config.google));
}

const HASH = /^[0-9a-f]{64}$/;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export type ConversionRecord = {
  jobId: string;
  leaseId: string;
  destination: Destination;
  conversion: Conversion;
  eventKey: string;
  eventTime: string;
  valueCents?: number;
  currency: string;
  user: { phSha256?: string; phE164Sha256?: string; emSha256?: string; externalIdSha256?: string };
  click: {
    fbclid?: string;
    fbc?: string;
    fbp?: string;
    gclid?: string;
    gbraid?: string;
    wbraid?: string;
    clickAt?: string;
    capturedAt?: string;
  };
  utm: { source?: string; medium?: string; campaign?: string; content?: string; term?: string };
};

const str = (value: unknown) => (typeof value === "string" && value ? value : undefined);
const hash = (value: unknown) =>
  typeof value === "string" && HASH.test(value) ? value : undefined;

export function parseRecord(raw: unknown): ConversionRecord | null {
  if (!raw || typeof raw !== "object") return null;
  const r = raw as Record<string, unknown>;
  const user = (r.user ?? {}) as Record<string, unknown>;
  const click = (r.click ?? {}) as Record<string, unknown>;
  const utm = (r.utm ?? {}) as Record<string, unknown>;
  if (typeof r.jobId !== "string" || !UUID.test(r.jobId)) return null;
  if (typeof r.leaseId !== "string" || !UUID.test(r.leaseId)) return null;
  if (!DESTINATIONS.includes(r.destination as Destination)) return null;
  if (!CONVERSIONS.includes(r.conversion as Conversion)) return null;
  if (typeof r.eventKey !== "string" || !/^[a-z0-9:_.-]{1,200}$/.test(r.eventKey)) return null;
  if (typeof r.eventTime !== "string" || Number.isNaN(Date.parse(r.eventTime))) return null;
  const valueCents =
    typeof r.valueCents === "number" && Number.isInteger(r.valueCents) && r.valueCents >= 0
      ? r.valueCents
      : undefined;
  return {
    jobId: r.jobId,
    leaseId: r.leaseId,
    destination: r.destination as Destination,
    conversion: r.conversion as Conversion,
    eventKey: r.eventKey,
    eventTime: r.eventTime,
    valueCents,
    currency: typeof r.currency === "string" && /^[A-Z]{3}$/.test(r.currency) ? r.currency : "BRL",
    user: {
      phSha256: hash(user.phSha256),
      phE164Sha256: hash(user.phE164Sha256),
      emSha256: hash(user.emSha256),
      externalIdSha256: hash(user.externalIdSha256),
    },
    click: {
      fbclid: str(click.fbclid),
      fbc: str(click.fbc),
      fbp: str(click.fbp),
      gclid: str(click.gclid),
      gbraid: str(click.gbraid),
      wbraid: str(click.wbraid),
      clickAt: str(click.clickAt),
      capturedAt: str(click.capturedAt),
    },
    utm: {
      source: str(utm.source),
      medium: str(utm.medium),
      campaign: str(utm.campaign),
      content: str(utm.content),
      term: str(utm.term),
    },
  };
}

/** fbc from fbclid when the page did not set the _fbc cookie: fb.1.<click ms>.<fbclid>. */
export function fbcFor(click: ConversionRecord["click"]): string | undefined {
  if (click.fbc) return click.fbc;
  if (!click.fbclid) return undefined;
  const at = Date.parse(click.clickAt ?? click.capturedAt ?? "");
  return Number.isNaN(at) ? undefined : `fb.1.${at}.${click.fbclid}`;
}

const reais = (cents: number) => Math.round(cents) / 100;

/** One Meta CAPI server event. action_source system_generated: the milestone comes from the CRM. */
export function metaEvent(record: ConversionRecord) {
  const user: Record<string, unknown> = {};
  if (record.user.phSha256) user.ph = [record.user.phSha256];
  if (record.user.emSha256) user.em = [record.user.emSha256];
  if (record.user.externalIdSha256) user.external_id = [record.user.externalIdSha256];
  const fbc = fbcFor(record.click);
  if (fbc) user.fbc = fbc;
  if (record.click.fbp) user.fbp = record.click.fbp;
  const event: Record<string, unknown> = {
    event_name: META_EVENT_NAME[record.conversion],
    event_time: Math.floor(Date.parse(record.eventTime) / 1000),
    event_id: record.eventKey,
    action_source: "system_generated",
    user_data: user,
  };
  const custom: Record<string, unknown> = {};
  if (record.conversion === "Purchase" && record.valueCents !== undefined) {
    custom.value = reais(record.valueCents);
    custom.currency = record.currency;
  }
  // Origem do lead (UTM gravada na captação): vai como propriedade customizada do evento.
  const { source, medium, campaign, content, term } = record.utm;
  if (source) custom.utm_source = source;
  if (medium) custom.utm_medium = medium;
  if (campaign) custom.utm_campaign = campaign;
  if (content) custom.utm_content = content;
  if (term) custom.utm_term = term;
  if (Object.keys(custom).length > 0) event.custom_data = custom;
  return event;
}

/** Google Ads dateTime: yyyy-mm-dd hh:mm:ss+00:00. */
export function googleDateTime(iso: string): string {
  return new Date(iso)
    .toISOString()
    .replace("T", " ")
    .replace(/\.\d{3}Z$/, "+00:00");
}

export function googleConversion(record: ConversionRecord, config: GoogleConfig) {
  const action = config.conversionActions[record.conversion];
  if (!action) return null;
  const click = record.click.gclid
    ? { gclid: record.click.gclid }
    : record.click.gbraid
      ? { gbraid: record.click.gbraid }
      : record.click.wbraid
        ? { wbraid: record.click.wbraid }
        : null;
  if (!click) return null;
  const identifiers: Record<string, string>[] = [];
  if (record.user.emSha256) identifiers.push({ hashedEmail: record.user.emSha256 });
  if (record.user.phE164Sha256) identifiers.push({ hashedPhoneNumber: record.user.phE164Sha256 });
  return {
    ...click,
    conversionAction: `customers/${config.customerId}/conversionActions/${action}`,
    conversionDateTime: googleDateTime(record.eventTime),
    orderId: record.eventKey,
    ...(record.valueCents !== undefined && record.conversion === "Purchase"
      ? { conversionValue: reais(record.valueCents), currencyCode: record.currency }
      : {}),
    ...(identifiers.length ? { userIdentifiers: identifiers } : {}),
  };
}

export type Outcome = { outcome: "SUCCEEDED" | "SKIPPED" | "RETRY" | "FAILED"; code: string };

/** 429/5xx/network: retry. Other 4xx: the request itself is wrong, retrying will not fix it. */
function byStatus(prefix: string, status: number): Outcome {
  if (status === 429 || status >= 500)
    return { outcome: "RETRY", code: `${prefix}_http_${status}` };
  return { outcome: "FAILED", code: `${prefix}_http_${status}` };
}

export async function sendMeta(
  fetcher: FetchLike,
  config: MetaConfig,
  record: ConversionRecord,
): Promise<Outcome> {
  const body: Record<string, unknown> = { data: [metaEvent(record)] };
  if (config.testEventCode) body.test_event_code = config.testEventCode;
  let response;
  try {
    response = await fetcher(
      `https://graph.facebook.com/${config.apiVersion}/${config.pixelId}/events`,
      {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          Authorization: `Bearer ${config.accessToken}`,
        },
        body: JSON.stringify(body),
      },
    );
  } catch {
    return { outcome: "RETRY", code: "meta_network_error" };
  }
  if (response.status < 200 || response.status >= 300) return byStatus("meta", response.status);
  const payload = (await response.json().catch(() => null)) as { events_received?: number } | null;
  return payload?.events_received && payload.events_received >= 1
    ? { outcome: "SUCCEEDED", code: config.testEventCode ? "meta_test_event_sent" : "meta_sent" }
    : { outcome: "RETRY", code: "meta_not_received" };
}

export async function googleAccessToken(
  fetcher: FetchLike,
  config: GoogleConfig,
): Promise<string | null> {
  try {
    const response = await fetcher("https://oauth2.googleapis.com/token", {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({
        grant_type: "refresh_token",
        client_id: config.clientId,
        client_secret: config.clientSecret,
        refresh_token: config.refreshToken,
      }).toString(),
    });
    if (response.status !== 200) return null;
    const payload = (await response.json().catch(() => null)) as { access_token?: unknown } | null;
    return typeof payload?.access_token === "string" ? payload.access_token : null;
  } catch {
    return null;
  }
}

export async function sendGoogle(
  fetcher: FetchLike,
  config: GoogleConfig,
  accessToken: string,
  record: ConversionRecord,
): Promise<Outcome> {
  const conversion = googleConversion(record, config);
  if (!conversion)
    return {
      outcome: "SKIPPED",
      code: config.conversionActions[record.conversion]
        ? "google_click_id_missing"
        : "google_conversion_action_missing",
    };
  const headers: Record<string, string> = {
    "Content-Type": "application/json",
    Authorization: `Bearer ${accessToken}`,
    "developer-token": config.developerToken,
  };
  if (config.loginCustomerId) headers["login-customer-id"] = config.loginCustomerId;
  let response;
  try {
    response = await fetcher(
      `https://googleads.googleapis.com/${config.apiVersion}/customers/${config.customerId}:uploadClickConversions`,
      {
        method: "POST",
        headers,
        body: JSON.stringify({ conversions: [conversion], partialFailure: true }),
      },
    );
  } catch {
    return { outcome: "RETRY", code: "google_network_error" };
  }
  if (response.status < 200 || response.status >= 300) return byStatus("google", response.status);
  const payload = (await response.json().catch(() => null)) as {
    partialFailureError?: unknown;
  } | null;
  return payload?.partialFailureError
    ? { outcome: "FAILED", code: "google_partial_failure" }
    : { outcome: "SUCCEEDED", code: "google_sent" };
}

export type AdsConversionsReport = {
  destinations: Destination[];
  claimed: number;
  skippedAtClaim: number;
  deferred: number;
  outcomes: Record<string, number>;
  codes: Record<string, number>;
};

async function rpc(client: RpcClient, name: string, args: Record<string, unknown>) {
  const { data, error } = await client.rpc(name, args);
  if (error) throw new Error(`${name}_failed`);
  return data;
}

export async function runAdsConversionsTick(
  deps: { service: RpcClient; fetch: FetchLike; config: AdsConversionsConfig },
  limit = 25,
): Promise<AdsConversionsReport> {
  const destinations = configuredDestinations(deps.config);
  const report: AdsConversionsReport = {
    destinations,
    claimed: 0,
    skippedAtClaim: 0,
    deferred: 0,
    outcomes: {},
    codes: {},
  };
  // No destination configured: nothing is claimed, the queue just waits.
  if (destinations.length === 0) return report;
  const claim = (await rpc(deps.service, "eva_ads_conversion_claim", {
    p_destinations: destinations,
    p_limit: limit,
  })) as Record<string, unknown> | null;
  const records = Array.isArray(claim?.records) ? claim.records : [];
  report.claimed = records.length;
  report.skippedAtClaim = typeof claim?.skipped === "number" ? claim.skipped : 0;
  report.deferred = typeof claim?.deferred === "number" ? claim.deferred : 0;

  let googleToken: string | null | undefined;
  for (const raw of records) {
    const record = parseRecord(raw);
    const jobId = (raw as Record<string, unknown> | null)?.jobId;
    const leaseId = (raw as Record<string, unknown> | null)?.leaseId;
    let result: Outcome;
    if (!record) result = { outcome: "FAILED", code: "ads_conversion_record_invalid" };
    else if (record.destination === "META" && deps.config.meta)
      result = await sendMeta(deps.fetch, deps.config.meta, record);
    else if (record.destination === "GOOGLE" && deps.config.google) {
      if (googleToken === undefined)
        googleToken = await googleAccessToken(deps.fetch, deps.config.google);
      result = googleToken
        ? await sendGoogle(deps.fetch, deps.config.google, googleToken, record)
        : { outcome: "RETRY", code: "google_oauth_failed" };
    } else result = { outcome: "RETRY", code: "destination_not_configured" };
    report.outcomes[result.outcome] = (report.outcomes[result.outcome] ?? 0) + 1;
    report.codes[result.code] = (report.codes[result.code] ?? 0) + 1;
    if (typeof jobId !== "string" || typeof leaseId !== "string") continue;
    await rpc(deps.service, "eva_ads_conversion_finish", {
      p_job_id: jobId,
      p_lease_id: leaseId,
      p_outcome: result.outcome,
      p_code: result.code,
    });
  }
  return report;
}
