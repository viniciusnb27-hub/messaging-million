// Adaptador da Meta Marketing API (Facebook e Instagram) para a Edge eva-meta-ads.
// Interface de domínio (MetaAdsProvider) sobre a base comum de provedores (core.ts):
// timeout por tentativa, retentativa opcional e uma linha de log por falha. Fetch e env
// são injetados. O token do System User do Business Manager só
// entra por NOME de env (META_ADS_ACCESS_TOKEN) e nunca é logado nem devolvido. Com
// META_ADS_APP_SECRET, toda chamada leva appsecret_proof (padrão da Meta para servidor).
// O chamador só roda com a flag eva.meta_ads ligada.

import {
  callProvider,
  fetchProvider,
  type FetchLike,
  NO_RETRY,
  type ProviderRuntime,
  ProviderTransportError,
  type RetryPolicy,
} from "./core.ts";
import { dateWindow } from "./ads-common.ts";
import { hmacSha256Hex } from "../hash.ts";

type Fetch = FetchLike;
type Env = (name: string) => string | undefined;

export type MetaLevel = "campaign" | "adset" | "ad";

export type MetaAsset = {
  kind: "ad_account" | "page" | "instagram";
  id: string;
  name: string | null;
  status: string | null;
  currency: string | null;
  timezone: string | null;
  parentId: string | null;
};

export type MetaObject = {
  level: MetaLevel;
  id: string;
  accountId: string;
  campaignId: string | null;
  adsetId: string | null;
  name: string | null;
  objective: string | null;
  status: string | null;
  effectiveStatus: string | null;
  dailyBudgetCents: number | null;
  lifetimeBudgetCents: number | null;
};

export type MetaInsight = {
  level: MetaLevel;
  objectId: string;
  date: string;
  accountId: string;
  campaignId: string | null;
  adsetId: string | null;
  name: string | null;
  spendCents: number;
  impressions: number;
  clicks: number;
  linkClicks: number;
  leads: number;
  registrations: number;
  trials: number;
  purchases: number;
  purchaseValueCents: number;
};

export type MetaControl =
  | { action: "pause" | "activate" }
  | { action: "set_daily_budget"; cents: number };

export class MetaAdsError extends Error {
  constructor(
    readonly code: string,
    readonly status = 502,
  ) {
    super(code);
  }
}

const GRAPH = "https://graph.facebook.com/";
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const ID = /^\d{1,30}$/;
const MAX_PAGES = 100;
const META_TIMEOUT_MS = 30_000;

export type MetaClient = {
  get(path: string, params?: Record<string, string>): Promise<Record<string, unknown>>;
  list(path: string, params?: Record<string, string>): Promise<Array<Record<string, unknown>>>;
  post(path: string, form: Record<string, string>): Promise<Record<string, unknown>>;
};

export { hmacSha256Hex };

/** Erro da Graph API -> código estável, sem texto da Meta (que pode citar ids). */
export function metaErrorCode(status: number, body: unknown): string {
  const error = (body as { error?: { code?: unknown; error_subcode?: unknown } } | null)?.error;
  const code = Number(error?.code);
  if (code === 190 || status === 401) return "meta_token_invalid";
  if (code === 10 || (code >= 200 && code <= 299)) return "meta_permission_missing";
  if (code === 4 || code === 17 || code === 32 || code === 613 || status === 429)
    return "meta_rate_limited";
  if (code === 100) return "meta_invalid_parameter";
  return `meta_http_${status}`;
}

export function createMetaClient(opts: { fetch: Fetch; env: Env }): MetaClient {
  // META_ADS_ACESS_TOKEN (sem um C) é o nome com que o secret foi criado em produção; aceito
  // como alternativa até o secret ser recriado com o nome certo. O nome certo sempre vence.
  const token =
    opts.env("META_ADS_ACCESS_TOKEN")?.trim() || opts.env("META_ADS_ACESS_TOKEN")?.trim();
  if (!token) throw new MetaAdsError("missing_env_meta_ads_access_token", 409);
  const appSecret = opts.env("META_ADS_APP_SECRET")?.trim();
  const version = opts.env("META_GRAPH_VERSION")?.trim() || "v23.0";
  if (!/^v\d{1,2}\.\d$/.test(version)) throw new MetaAdsError("meta_graph_version_invalid", 409);
  const proof = appSecret ? hmacSha256Hex(appSecret, token) : Promise.resolve(null);
  const headers = { Authorization: `Bearer ${token}` };

  const withProof = async (url: URL) => {
    const value = await proof;
    if (value && !url.searchParams.has("appsecret_proof"))
      url.searchParams.set("appsecret_proof", value);
    return url.toString();
  };
  const call = async (url: string, init: RequestInit = {}) => {
    let response: Response;
    try {
      response = await fetchProvider(opts.fetch, url, init, META_TIMEOUT_MS);
    } catch (error) {
      throw new MetaAdsError(
        error instanceof ProviderTransportError && error.kind === "timeout"
          ? "meta_timeout"
          : "meta_unreachable",
        504,
      );
    }
    const body = await response.json().catch(() => null);
    if (!response.ok) throw new MetaAdsError(metaErrorCode(response.status, body));
    return (body ?? {}) as Record<string, unknown>;
  };
  const build = (path: string, params: Record<string, string> = {}) => {
    const url = new URL(`${GRAPH}${version}/${path.replace(/^\//, "")}`);
    for (const [key, value] of Object.entries(params)) url.searchParams.set(key, value);
    return url;
  };

  return {
    async get(path, params) {
      return call(await withProof(build(path, params)), { headers });
    },
    async list(path, params) {
      const rows: Array<Record<string, unknown>> = [];
      let url: string | null = await withProof(build(path, { limit: "500", ...params }));
      for (let page = 0; url && page < MAX_PAGES; page += 1) {
        const body = await call(url, { headers });
        for (const item of (body.data as Array<Record<string, unknown>> | undefined) ?? [])
          rows.push(item);
        const next = (body.paging as { next?: unknown } | undefined)?.next;
        url =
          typeof next === "string" && next.startsWith(GRAPH)
            ? await withProof(new URL(next))
            : null;
      }
      // Cortar a lista em silêncio faria o gasto sair menor que o real.
      if (url) throw new MetaAdsError("meta_pagination_limit", 409);
      return rows;
    },
    async post(path, form) {
      const body = new URLSearchParams(form);
      const value = await proof;
      if (value) body.set("appsecret_proof", value);
      return call(build(path).toString(), {
        method: "POST",
        headers: { ...headers, "Content-Type": "application/x-www-form-urlencoded" },
        body,
      });
    },
  };
}

const text = (value: unknown, max = 300): string | null => {
  if (typeof value !== "string" && typeof value !== "number") return null;
  const out = String(value).trim().slice(0, max);
  return out || null;
};
const id = (value: unknown): string | null => {
  const out = text(value, 40);
  return out && ID.test(out) ? out : null;
};
const count = (value: unknown): number => {
  const n = Number(value);
  return Number.isFinite(n) && n > 0 ? Math.round(n) : 0;
};
/** "123.45" (moeda da conta) -> 12345 centavos. */
export function decimalToCents(value: unknown): number {
  const n = Number(value);
  return Number.isFinite(n) && n > 0 ? Math.round(n * 100) : 0;
}
/** Orçamento da Meta já vem na menor unidade da moeda (centavos em BRL). */
const minorUnits = (value: unknown): number | null => {
  if (value === undefined || value === null || value === "") return null;
  const n = Number(value);
  return Number.isFinite(n) && n >= 0 ? Math.round(n) : null;
};
export function normalizeAccountId(value: string): string {
  const account = value.startsWith("act_") ? value : `act_${value}`;
  if (!/^act_\d{1,30}$/.test(account)) throw new MetaAdsError("meta_ad_account_invalid", 409);
  return account;
}

// Ações da Meta já agregadas (Pixel + Conversions API deduplicados). Usa o primeiro tipo
// presente da lista para não contar o mesmo evento duas vezes.
const ACTION_TYPES = {
  leads: ["lead", "onsite_conversion.lead_grouped", "offsite_conversion.fb_pixel_lead"],
  registrations: [
    "complete_registration",
    "omni_complete_registration",
    "offsite_conversion.fb_pixel_complete_registration",
  ],
  trials: ["start_trial", "omni_start_trial", "offsite_conversion.fb_pixel_start_trial"],
  purchases: ["purchase", "omni_purchase", "offsite_conversion.fb_pixel_purchase"],
} as const;

function pick(list: unknown, types: readonly string[]): number {
  if (!Array.isArray(list)) return 0;
  for (const type of types) {
    const hit = list.find((a) => (a as { action_type?: unknown })?.action_type === type) as
      | { value?: unknown }
      | undefined;
    if (hit) return Number(hit.value) || 0;
  }
  return 0;
}

export function parseActions(actions: unknown, actionValues: unknown) {
  return {
    leads: Math.round(pick(actions, ACTION_TYPES.leads)),
    registrations: Math.round(pick(actions, ACTION_TYPES.registrations)),
    trials: Math.round(pick(actions, ACTION_TYPES.trials)),
    purchases: Math.round(pick(actions, ACTION_TYPES.purchases)),
    purchaseValueCents: decimalToCents(pick(actionValues, ACTION_TYPES.purchases)),
  };
}

export { dateWindow };

/** Contas de anúncio, páginas e contas do Instagram que o System User enxerga. */
export async function discoverAssets(client: MetaClient): Promise<MetaAsset[]> {
  const assets: MetaAsset[] = [];
  for (const item of await client.list("me/adaccounts", {
    fields: "id,name,currency,timezone_name,account_status",
  })) {
    const accountId = text(item.id, 40);
    if (!accountId || !/^act_\d{1,30}$/.test(accountId)) continue;
    assets.push({
      kind: "ad_account",
      id: accountId,
      name: text(item.name, 200),
      status: text(item.account_status, 40),
      currency: text(item.currency, 3),
      timezone: text(item.timezone_name, 60),
      parentId: null,
    });
  }
  for (const item of await client.list("me/accounts", {
    fields: "id,name,instagram_business_account{id,username}",
  })) {
    const pageId = id(item.id);
    if (!pageId) continue;
    assets.push({
      kind: "page",
      id: pageId,
      name: text(item.name, 200),
      status: null,
      currency: null,
      timezone: null,
      parentId: null,
    });
    const ig = item.instagram_business_account as { id?: unknown; username?: unknown } | undefined;
    const igId = id(ig?.id);
    if (igId)
      assets.push({
        kind: "instagram",
        id: igId,
        name: text(ig?.username, 200),
        status: null,
        currency: null,
        timezone: null,
        parentId: pageId,
      });
  }
  return assets;
}

/** Campanhas, conjuntos e anúncios (status e orçamento) de uma conta. */
export async function fetchObjects(client: MetaClient, account: string): Promise<MetaObject[]> {
  const out: MetaObject[] = [];
  const specs: Array<[MetaLevel, string, string]> = [
    [
      "campaign",
      "campaigns",
      "id,name,objective,status,effective_status,daily_budget,lifetime_budget",
    ],
    ["adset", "adsets", "id,name,campaign_id,status,effective_status,daily_budget,lifetime_budget"],
    ["ad", "ads", "id,name,campaign_id,adset_id,status,effective_status"],
  ];
  for (const [level, edge, fields] of specs) {
    for (const item of await client.list(`${account}/${edge}`, { fields })) {
      const objectId = id(item.id);
      if (!objectId) continue;
      out.push({
        level,
        id: objectId,
        accountId: account,
        campaignId: level === "campaign" ? objectId : id(item.campaign_id),
        adsetId: level === "adset" ? objectId : id(item.adset_id),
        name: text(item.name),
        objective: text(item.objective, 60),
        status: text(item.status, 40),
        effectiveStatus: text(item.effective_status, 40),
        dailyBudgetCents: minorUnits(item.daily_budget),
        lifetimeBudgetCents: minorUnits(item.lifetime_budget),
      });
    }
  }
  return out;
}

/** Insights por dia num nível. Só aceita conta em BRL (o ROI da Eva é em reais). */
export async function fetchInsights(
  client: MetaClient,
  account: string,
  level: MetaLevel,
  since: string,
  until: string,
): Promise<MetaInsight[]> {
  const rows: MetaInsight[] = [];
  const items = await client.list(`${account}/insights`, {
    level,
    fields:
      "campaign_id,campaign_name,adset_id,adset_name,ad_id,ad_name,spend,impressions,clicks," +
      "inline_link_clicks,actions,action_values,account_currency",
    time_increment: "1",
    time_range: JSON.stringify({ since, until }),
  });
  for (const item of items) {
    const date = String(item.date_start ?? "");
    if (!DATE.test(date)) continue;
    if (item.account_currency && item.account_currency !== "BRL")
      throw new MetaAdsError("meta_currency_not_brl", 409);
    const objectId = id(item[`${level}_id`]);
    if (!objectId) continue;
    rows.push({
      level,
      objectId,
      date,
      accountId: account,
      campaignId: id(item.campaign_id),
      adsetId: id(item.adset_id),
      name: text(item[`${level}_name`]),
      spendCents: decimalToCents(item.spend),
      impressions: count(item.impressions),
      clicks: count(item.clicks),
      linkClicks: count(item.inline_link_clicks),
      ...parseActions(item.actions, item.action_values),
    });
  }
  return rows;
}

/** Pausar, ativar ou mudar o orçamento diário; lê de volta para confirmar. */
export async function applyControl(
  client: MetaClient,
  objectId: string,
  control: MetaControl,
): Promise<{ status: string | null; dailyBudgetCents: number | null }> {
  if (!ID.test(objectId)) throw new MetaAdsError("meta_object_invalid", 409);
  const form: Record<string, string> =
    control.action === "set_daily_budget"
      ? { daily_budget: String(Math.round(control.cents)) }
      : { status: control.action === "pause" ? "PAUSED" : "ACTIVE" };
  if (control.action === "set_daily_budget" && !(control.cents >= 100))
    throw new MetaAdsError("meta_budget_invalid", 409);
  await client.post(objectId, form);
  const back = await client.get(objectId, { fields: "status,daily_budget" });
  const status = text(back.status, 40);
  const dailyBudgetCents = minorUnits(back.daily_budget);
  if (control.action === "set_daily_budget" && dailyBudgetCents !== Math.round(control.cents))
    throw new MetaAdsError("meta_change_not_confirmed");
  if (control.action !== "set_daily_budget" && status !== form.status)
    throw new MetaAdsError("meta_change_not_confirmed");
  return { status, dailyBudgetCents };
}

// ── Interface de domínio ─────────────────────────────────────────────────────────────────
export interface MetaAdsProvider {
  listAssets(): Promise<MetaAsset[]>;
  listObjects(account: string): Promise<MetaObject[]>;
  listInsights(
    account: string,
    level: MetaLevel,
    since: string,
    until: string,
  ): Promise<MetaInsight[]>;
  applyControl(
    objectId: string,
    control: MetaControl,
  ): Promise<{ status: string | null; dailyBudgetCents: number | null }>;
}

const RETRYABLE = /^(meta_rate_limited|meta_timeout|meta_unreachable|meta_http_5dd)$/;

/**
 * Implementação real. Sem retentativa por padrão (NO_RETRY). Mudar status ou orçamento nunca
 * é retentado: a Meta pode ter aplicado e o pedido só vale uma vez.
 */
export function createMetaAdsProvider(input: {
  env: Env;
  retry?: RetryPolicy;
  runtime?: ProviderRuntime;
}): MetaAdsProvider {
  const run = <T>(
    operation: string,
    retry: RetryPolicy,
    work: (client: MetaClient) => Promise<T>,
  ): Promise<T> =>
    callProvider({
      provider: "meta",
      operation,
      retry,
      runtime: input.runtime,
      attempt: (fetchImpl) => work(createMetaClient({ fetch: fetchImpl, env: input.env })),
      classify: (error) =>
        error instanceof MetaAdsError
          ? { reasonCode: error.code, status: error.status, retryable: RETRYABLE.test(error.code) }
          : { reasonCode: "meta_adapter_unexpected", retryable: false },
    });
  const reads = input.retry ?? NO_RETRY;
  return {
    listAssets: () => run("listar_contas_paginas_instagram", reads, discoverAssets),
    listObjects: (account) =>
      run("listar_campanhas_conjuntos_anuncios", reads, (client) => fetchObjects(client, account)),
    listInsights: (account, level, since, until) =>
      run("ler_insights", reads, (client) => fetchInsights(client, account, level, since, until)),
    applyControl: (objectId, control) =>
      run("aplicar_controle", NO_RETRY, (client) => applyControl(client, objectId, control)),
  };
}

/** Implementação falsa para testes e homologação: guarda os controles, sem rede. */
export type FakeMetaAdsProvider = MetaAdsProvider & {
  controls: Array<{ objectId: string; control: MetaControl }>;
};

export function createFakeMetaAdsProvider(
  data: { assets?: MetaAsset[]; objects?: MetaObject[]; insights?: MetaInsight[] } = {},
): FakeMetaAdsProvider {
  const controls: FakeMetaAdsProvider["controls"] = [];
  return {
    controls,
    listAssets: async () => data.assets ?? [],
    listObjects: async (account) => (data.objects ?? []).filter((o) => o.accountId === account),
    listInsights: async (account, level) =>
      (data.insights ?? []).filter((i) => i.accountId === account && i.level === level),
    applyControl: async (objectId, control) => {
      controls.push({ objectId, control });
      return {
        status:
          control.action === "pause" ? "PAUSED" : control.action === "activate" ? "ACTIVE" : null,
        dailyBudgetCents: control.action === "set_daily_budget" ? Math.round(control.cents) : null,
      };
    },
  };
}
