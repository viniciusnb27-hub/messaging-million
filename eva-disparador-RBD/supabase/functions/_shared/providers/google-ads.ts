/**
 * Adaptador do Google Ads (REST), sobre a base comum de provedores (core.ts).
 *
 * O Google Ads é fonte de dados da Eva: gasto, métricas e controles de campanha. ROI, CPL, CAC e
 * ROAS não são calculados aqui (frente ROI, #809).
 *
 * Interface de domínio (`GoogleAdsProvider`) sem tipo do Google vazando, implementação real
 * (`createGoogleAdsProvider`) e falsa (`createFakeGoogleAdsProvider`, para CI e homologação).
 * Leituras retentam 3 vezes com recuo; mudanças (mutate) nunca retentam.
 *
 * Segredos (só nomes, Function secrets): GOOGLE_ADS_DEVELOPER_TOKEN, GOOGLE_ADS_CLIENT_ID,
 * GOOGLE_ADS_CLIENT_SECRET, GOOGLE_ADS_REFRESH_TOKEN, opcionais GOOGLE_ADS_LOGIN_CUSTOMER_ID (MCC)
 * e GOOGLE_ADS_API_VERSION. O customer ID da conta fica na config da flag eva.google_ads_sync.
 */
import {
  NO_RETRY,
  type FetchLike,
  type ProviderFailureView,
  type ProviderRuntime,
  ProviderTransportError,
  type RetryPolicy,
  callProvider,
  fetchProvider,
} from "./core.ts";

import { dateWindow, saoPauloDay } from "./ads-common.ts";

export type { FetchLike } from "./core.ts";

export const GOOGLE_ADS_DEFAULT_API_VERSION = "v23";
const TOKEN_URL = "https://oauth2.googleapis.com/token";
const API_HOST = "https://googleads.googleapis.com";
const REQUEST_TIMEOUT_MS = 20_000;
const MAX_SEARCH_PAGES = 50;
const READ_RETRY: RetryPolicy = { maxAttempts: 3, baseDelayMs: 500, maxDelayMs: 4_000 };

export type GoogleAdsCredentials = {
  developerToken: string;
  clientId: string;
  clientSecret: string;
  refreshToken: string;
  loginCustomerId?: string;
  apiVersion: string;
};

export class GoogleAdsError extends Error {
  constructor(
    readonly code: string,
    readonly status = 502,
    readonly retryable = false,
  ) {
    super(code);
  }
}

export function digitsOnly(value: string | null | undefined): string {
  return (value ?? "").replace(/\D/g, "");
}

export function loadCredentials(env: (name: string) => string | undefined): GoogleAdsCredentials {
  const read = (name: string) => env(name)?.trim() ?? "";
  const missing = [
    "GOOGLE_ADS_DEVELOPER_TOKEN",
    "GOOGLE_ADS_CLIENT_ID",
    "GOOGLE_ADS_CLIENT_SECRET",
    "GOOGLE_ADS_REFRESH_TOKEN",
  ].filter((name) => !read(name));
  if (missing.length) throw new GoogleAdsError("google_ads_secrets_missing", 409);
  const version = read("GOOGLE_ADS_API_VERSION") || GOOGLE_ADS_DEFAULT_API_VERSION;
  if (!/^v\d{1,3}$/.test(version)) throw new GoogleAdsError("google_ads_api_version_invalid", 409);
  const login = digitsOnly(read("GOOGLE_ADS_LOGIN_CUSTOMER_ID"));
  return {
    developerToken: read("GOOGLE_ADS_DEVELOPER_TOKEN"),
    clientId: read("GOOGLE_ADS_CLIENT_ID"),
    clientSecret: read("GOOGLE_ADS_CLIENT_SECRET"),
    refreshToken: read("GOOGLE_ADS_REFRESH_TOKEN"),
    loginCustomerId: login || undefined,
    apiVersion: version,
  };
}

function classify(error: unknown): ProviderFailureView {
  if (error instanceof GoogleAdsError) {
    return { reasonCode: error.code, status: error.status, retryable: error.retryable };
  }
  if (error instanceof ProviderTransportError) {
    return { reasonCode: `google_ads_${error.kind}`, retryable: true };
  }
  return { reasonCode: "google_ads_unknown", retryable: false };
}

/** ProviderTransportError vira GoogleAdsError já classificado para o chamador. */
function asGoogleAdsError(error: unknown): unknown {
  if (error instanceof ProviderTransportError) {
    return new GoogleAdsError(`google_ads_${error.kind}`, 503, true);
  }
  return error;
}

function httpFailure(status: number): GoogleAdsError {
  if (status === 401) return new GoogleAdsError("google_ads_unauthorized", 502);
  if (status === 403) return new GoogleAdsError("google_ads_forbidden", 502);
  if (status === 429) return new GoogleAdsError("google_ads_rate_limited", 429, true);
  return new GoogleAdsError("google_ads_api_error", 502, status >= 500);
}

/** Troca o refresh token por um access token curto (OAuth 2.0). */
export async function fetchAccessToken(
  credentials: GoogleAdsCredentials,
  runtime: ProviderRuntime = {},
): Promise<string> {
  const body = new URLSearchParams({
    client_id: credentials.clientId,
    client_secret: credentials.clientSecret,
    refresh_token: credentials.refreshToken,
    grant_type: "refresh_token",
  });
  try {
    return await callProvider({
      provider: "google",
      operation: "oauth_token",
      retry: READ_RETRY,
      runtime,
      classify,
      attempt: async (fetchImpl) => {
        const response = await fetchProvider(
          fetchImpl,
          TOKEN_URL,
          {
            method: "POST",
            headers: { "content-type": "application/x-www-form-urlencoded" },
            body,
          },
          REQUEST_TIMEOUT_MS,
        );
        const data = (await response.json().catch(() => ({}))) as {
          access_token?: string;
          error?: string;
        };
        if (!response.ok || !data.access_token) {
          throw new GoogleAdsError(
            data.error === "invalid_grant"
              ? "google_ads_refresh_token_invalid"
              : "google_ads_oauth_failed",
            response.status === 400 || response.status === 401 ? 409 : 502,
            response.status >= 500,
          );
        }
        return data.access_token;
      },
    });
  } catch (error) {
    throw asGoogleAdsError(error);
  }
}

function headers(credentials: GoogleAdsCredentials, accessToken: string): Record<string, string> {
  return {
    authorization: `Bearer ${accessToken}`,
    "developer-token": credentials.developerToken,
    "content-type": "application/json",
    ...(credentials.loginCustomerId ? { "login-customer-id": credentials.loginCustomerId } : {}),
  };
}

async function apiCall(
  credentials: GoogleAdsCredentials,
  accessToken: string,
  customerId: string,
  path: string,
  payload: unknown,
  runtime: ProviderRuntime,
  retry: RetryPolicy,
): Promise<unknown> {
  const url = `${API_HOST}/${credentials.apiVersion}/customers/${customerId}/${path}`;
  try {
    return await callProvider({
      provider: "google",
      operation: path,
      retry,
      runtime,
      classify,
      attempt: async (fetchImpl) => {
        const response = await fetchProvider(
          fetchImpl,
          url,
          {
            method: "POST",
            headers: headers(credentials, accessToken),
            body: JSON.stringify(payload),
          },
          REQUEST_TIMEOUT_MS,
        );
        if (!response.ok) throw httpFailure(response.status);
        return response.json();
      },
    });
  } catch (error) {
    throw asGoogleAdsError(error);
  }
}

/** Janela de leitura no dia de São Paulo (mesmo corte da Meta e do relatório de retorno). */
export function dateRange(daysBack: number, now = new Date()): { start: string; end: string } {
  const { since, until } = dateWindow(now, daysBack);
  return { start: since, end: until };
}

export function campaignQuery(start: string, end: string): string {
  return [
    "SELECT customer.currency_code, campaign.id, campaign.name, campaign.status, campaign.campaign_budget,",
    "campaign_budget.amount_micros, segments.date, metrics.cost_micros, metrics.impressions,",
    "metrics.clicks, metrics.conversions, metrics.conversions_value",
    `FROM campaign WHERE segments.date BETWEEN '${start}' AND '${end}'`,
    "AND campaign.status != 'REMOVED'",
  ].join(" ");
}

export function clickQuery(day: string): string {
  return `SELECT click_view.gclid, campaign.id, segments.date FROM click_view WHERE segments.date = '${day}'`;
}

export type CampaignDayRow = {
  campaign_id: string;
  spend_date: string;
  campaign_name: string;
  campaign_status: string | null;
  budget_micros: number | null;
  currency: string;
  cost_micros: number;
  impressions: number;
  clicks: number;
  conversions: number;
  conversions_value: number;
};

export type ClickRow = { gclid: string; campaign_id: string; click_date: string };

export type CampaignChange = {
  campaign_id: string;
  action: "pause" | "enable" | "set_budget";
  to_budget_micros?: number | null;
};

// Google Ads API rows: only the fields read here are typed; the rest stays unknown.
type GoogleAdsField = {
  [key: string]: unknown;
  id?: unknown;
  name?: unknown;
  status?: unknown;
  date?: unknown;
  campaignBudget?: string;
  amountMicros?: unknown;
  gclid?: unknown;
  clicks?: unknown;
  conversions?: unknown;
  conversionsValue?: unknown;
  costMicros?: unknown;
  impressions?: unknown;
};
type Result = {
  [key: string]: unknown;
  results?: Result[];
  campaign?: GoogleAdsField;
  segments?: GoogleAdsField;
  metrics?: GoogleAdsField;
  campaignBudget?: GoogleAdsField;
  customer?: { currencyCode?: unknown };
  clickView?: GoogleAdsField;
};

const num = (value: unknown): number => {
  const parsed = Number(value ?? 0);
  return Number.isFinite(parsed) ? parsed : 0;
};

/** Resposta de searchStream (lista de lotes, cada um com results[]) ou search (um lote). */
export function flattenResults(payload: unknown): Result[] {
  const batches = Array.isArray(payload) ? payload : [payload];
  return batches.flatMap((batch) =>
    Array.isArray((batch as Result | null)?.results) ? ((batch as Result).results ?? []) : [],
  );
}

export function parseCampaignRows(payload: unknown, currency = "BRL"): CampaignDayRow[] {
  return flattenResults(payload).flatMap((row) => {
    // O ROI da Eva é em reais: gasto em outra moeda seria lido como centavos de real.
    const rowCurrency = row.customer?.currencyCode;
    if (typeof rowCurrency === "string" && rowCurrency !== currency)
      throw new GoogleAdsError("google_ads_currency_not_brl", 409);
    const id = String(row.campaign?.id ?? "");
    const date = String(row.segments?.date ?? "");
    if (!/^\d+$/.test(id) || !/^\d{4}-\d{2}-\d{2}$/.test(date)) return [];
    const budget = row.campaignBudget?.amountMicros;
    return [
      {
        campaign_id: id,
        spend_date: date,
        campaign_name: String(row.campaign?.name ?? id).slice(0, 200),
        campaign_status: row.campaign?.status ? String(row.campaign.status) : null,
        budget_micros: budget === undefined ? null : Math.round(num(budget)),
        currency,
        cost_micros: Math.round(num(row.metrics?.costMicros)),
        impressions: Math.round(num(row.metrics?.impressions)),
        clicks: Math.round(num(row.metrics?.clicks)),
        conversions: num(row.metrics?.conversions),
        conversions_value: num(row.metrics?.conversionsValue),
      },
    ];
  });
}

export function parseClickRows(payload: unknown): ClickRow[] {
  return flattenResults(payload).flatMap((row) => {
    const gclid = String(row.clickView?.gclid ?? "");
    const campaign = String(row.campaign?.id ?? "");
    const date = String(row.segments?.date ?? "");
    if (gclid.length < 10 || !/^\d+$/.test(campaign) || !/^\d{4}-\d{2}-\d{2}$/.test(date))
      return [];
    return [{ gclid, campaign_id: campaign, click_date: date }];
  });
}

/** Linha de gasto no formato do ROI (#809): eva_ads_spend_ingest(empresa, 'google_api', rows). */
export function toSpendIngestRows(rows: CampaignDayRow[]) {
  return rows.map((row) => ({
    date: row.spend_date,
    campaignKey: row.campaign_id,
    campaignName: row.campaign_name,
    amountCents: Math.round(row.cost_micros / 10000),
  }));
}

/** Interface de domínio: quem chama não vê REST, OAuth nem GAQL. */
export interface GoogleAdsProvider {
  readCampaigns(customerId: string, daysBack: number, now?: Date): Promise<CampaignDayRow[]>;
  readClicks(customerId: string, daysBack: number, now?: Date): Promise<ClickRow[]>;
  applyChange(customerId: string, change: CampaignChange): Promise<void>;
}

export function createGoogleAdsProvider(
  credentials: GoogleAdsCredentials,
  runtime: ProviderRuntime = {},
): GoogleAdsProvider {
  let token: Promise<string> | null = null;
  const accessToken = () => (token ??= fetchAccessToken(credentials, runtime));
  const call = async (customerId: string, path: string, payload: unknown, retry: RetryPolicy) =>
    apiCall(credentials, await accessToken(), customerId, path, payload, runtime, retry);
  /** googleAds:search devolve até 10 mil linhas por página; segue o nextPageToken até o fim. */
  const searchAll = async (customerId: string, query: string): Promise<unknown[]> => {
    const pages: unknown[] = [];
    let pageToken: string | undefined;
    for (let page = 0; page < MAX_SEARCH_PAGES; page += 1) {
      const body = (await call(
        customerId,
        "googleAds:search",
        pageToken ? { query, pageToken } : { query },
        READ_RETRY,
      )) as { nextPageToken?: unknown } | null;
      pages.push(body);
      if (typeof body?.nextPageToken !== "string" || !body.nextPageToken) return pages;
      pageToken = body.nextPageToken;
    }
    throw new GoogleAdsError("google_ads_pagination_limit", 409);
  };

  return {
    async readCampaigns(customerId, daysBack, now = new Date()) {
      const { start, end } = dateRange(daysBack, now);
      return parseCampaignRows(await searchAll(customerId, campaignQuery(start, end)));
    },

    /** click_view só aceita um dia por consulta e guarda 90 dias; lê no máximo 3 dias. */
    async readClicks(customerId, daysBack, now = new Date()) {
      const rows: ClickRow[] = [];
      for (let offset = 0; offset < Math.min(daysBack, 3); offset += 1) {
        rows.push(
          ...parseClickRows(await searchAll(customerId, clickQuery(saoPauloDay(now, offset)))),
        );
      }
      return rows;
    },

    /** Pausar e ativar mudam campaign.status; orçamento muda campaign_budget.amount_micros. */
    async applyChange(customerId, change) {
      if (!/^\d+$/.test(change.campaign_id)) {
        throw new GoogleAdsError("google_ads_campaign_invalid", 422);
      }
      if (change.action === "set_budget") {
        const amount = Math.round(num(change.to_budget_micros));
        if (amount <= 0) throw new GoogleAdsError("google_ads_budget_invalid", 422);
        const found = await call(
          customerId,
          "googleAds:search",
          {
            query: `SELECT campaign.campaign_budget FROM campaign WHERE campaign.id = ${change.campaign_id}`,
          },
          READ_RETRY,
        );
        const budgetName = flattenResults(found)[0]?.campaign?.campaignBudget;
        if (
          typeof budgetName !== "string" ||
          !/^customers\/\d+\/campaignBudgets\/\d+$/.test(budgetName)
        ) {
          throw new GoogleAdsError("google_ads_budget_not_found", 404);
        }
        await call(
          customerId,
          "campaignBudgets:mutate",
          {
            operations: [
              {
                updateMask: "amount_micros",
                update: { resourceName: budgetName, amountMicros: String(amount) },
              },
            ],
          },
          NO_RETRY,
        );
        return;
      }
      await call(
        customerId,
        "campaigns:mutate",
        {
          operations: [
            {
              updateMask: "status",
              update: {
                resourceName: `customers/${customerId}/campaigns/${change.campaign_id}`,
                status: change.action === "pause" ? "PAUSED" : "ENABLED",
              },
            },
          ],
        },
        NO_RETRY,
      );
    },
  };
}

/** Implementação falsa: sem rede, para CI e homologação. Guarda as mudanças aplicadas. */
export function createFakeGoogleAdsProvider(
  data: { campaigns?: CampaignDayRow[]; clicks?: ClickRow[] } = {},
): GoogleAdsProvider & { applied: CampaignChange[] } {
  const applied: CampaignChange[] = [];
  return {
    applied,
    readCampaigns: async () => data.campaigns ?? [],
    readClicks: async () => data.clicks ?? [],
    applyChange: async (_customerId, change) => {
      applied.push(change);
    },
  };
}
