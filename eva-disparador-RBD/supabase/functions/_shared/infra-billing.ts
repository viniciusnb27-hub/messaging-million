// Leitura do custo de infraestrutura (GitHub, Supabase, Contabo) para contas a pagar.
// Nenhum dos três tem API de fatura: lê-se o custo real que cada um expõe e converte-se para BRL
// pelo PTAX do dia. Parsers puros (sem rede, sem Deno) e coletores com `fetcher` injetado.
// Nunca loga nem devolve token, senha ou corpo de resposta: só números e códigos fixos.

export type SupplierKey = "infra_github" | "infra_supabase" | "infra_contabo";
export type Currency = "BRL" | "USD" | "EUR";
export type Fetcher = (url: string, init: RequestInit) => Promise<Response>;

export type Reading = {
  supplier_key: SupplierKey;
  competence_month: string;
  currency: Currency;
  original_cents: number;
  fx_rate: number | null;
  detail: Record<string, unknown>;
};
/** Leitura em moeda do fornecedor, ainda sem câmbio. */
export type RawReading = Omit<Reading, "fx_rate">;

export class InfraBillingError extends Error {
  constructor(readonly code: string) {
    super(code);
  }
}

const num = (value: unknown): number => {
  const parsed = typeof value === "string" ? Number(value) : (value as number);
  return typeof parsed === "number" && Number.isFinite(parsed) ? parsed : 0;
};
const toCents = (amount: number) => Math.round(amount * 100);
const isObject = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

/** Mês de competência atual e anterior (AAAA-MM-01), na data de São Paulo. */
export function competenceMonths(now: Date): { previous: string; current: string } {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: "America/Sao_Paulo",
    year: "numeric",
    month: "2-digit",
  }).formatToParts(now);
  const year = Number(parts.find((p) => p.type === "year")?.value);
  const month = Number(parts.find((p) => p.type === "month")?.value);
  const pad = (y: number, m: number) => `${y}-${String(m).padStart(2, "0")}-01`;
  return {
    current: pad(year, month),
    previous: month === 1 ? pad(year - 1, 12) : pad(year, month - 1),
  };
}

// ── GitHub ──────────────────────────────────────────────────────────────────────────────────
/** Soma do netAmount (USD) das linhas de uso do mês. */
export function parseGithubUsage(body: unknown): { usdCents: number; items: number } {
  const rows = isObject(body) && Array.isArray(body.usageItems) ? body.usageItems : null;
  if (!rows) throw new InfraBillingError("github_unexpected_response");
  let total = 0;
  for (const row of rows) if (isObject(row)) total += num(row.netAmount);
  return { usdCents: toCents(total), items: rows.length };
}

export async function collectGithub(input: {
  fetcher: Fetcher;
  token: string;
  orgs: readonly string[];
  month: string;
}): Promise<RawReading> {
  const [year, month] = input.month.split("-");
  let usdCents = 0;
  const perOrg: Record<string, number> = {};
  for (const org of input.orgs) {
    const url = `https://api.github.com/organizations/${encodeURIComponent(org)}/settings/billing/usage?year=${Number(year)}&month=${Number(month)}`;
    const response = await input.fetcher(url, {
      headers: {
        Authorization: `Bearer ${input.token}`,
        Accept: "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "eva-infra-billing-sync",
      },
    });
    if (response.status === 401 || response.status === 403 || response.status === 404) {
      throw new InfraBillingError(`github_org_${response.status}`);
    }
    if (!response.ok) throw new InfraBillingError(`github_http_${response.status}`);
    const parsed = parseGithubUsage(await response.json());
    perOrg[org] = parsed.usdCents;
    usdCents += parsed.usdCents;
  }
  return {
    supplier_key: "infra_github",
    competence_month: input.month,
    currency: "USD",
    original_cents: usdCents,
    detail: { source: "billing_usage", orgs: perOrg },
  };
}

// ── Supabase ────────────────────────────────────────────────────────────────────────────────
export const SUPABASE_DEFAULT_PLAN_USD: Record<string, number> = { free: 0, pro: 25, team: 599 };
const HOURS_PER_MONTH = 730;

export function parseSupabaseOrgPlan(body: unknown): string {
  const plan = isObject(body) && typeof body.plan === "string" ? body.plan.toLowerCase() : "";
  if (!plan) throw new InfraBillingError("supabase_unexpected_response");
  return plan;
}

export function parseSupabaseProjects(body: unknown, orgSlug: string): string[] {
  if (!Array.isArray(body)) throw new InfraBillingError("supabase_unexpected_response");
  const refs: string[] = [];
  for (const project of body) {
    if (!isObject(project) || typeof project.ref !== "string") continue;
    const org = project.organization_slug ?? project.organization_id;
    if (org !== undefined && org !== orgSlug) continue;
    if (
      typeof project.status === "string" &&
      /^(INACTIVE|REMOVED|GOING_DOWN)$/i.test(project.status)
    )
      continue;
    refs.push(project.ref);
  }
  return refs;
}

/** Soma mensal (USD, em centavos) dos addons selecionados de um projeto. Preço por hora vira mensal. */
export function parseSupabaseAddons(body: unknown): { usdCents: number; addons: string[] } {
  if (!isObject(body) || !Array.isArray(body.selected_addons)) {
    throw new InfraBillingError("supabase_unexpected_response");
  }
  let total = 0;
  const addons: string[] = [];
  for (const addon of body.selected_addons) {
    if (!isObject(addon) || !isObject(addon.variant)) continue;
    const price = addon.variant.price;
    if (!isObject(price)) continue;
    const amount = num(price.amount);
    total += price.interval === "hourly" ? amount * HOURS_PER_MONTH : amount;
    addons.push(typeof addon.type === "string" ? addon.type : "addon");
  }
  return { usdCents: toCents(total), addons };
}

export async function collectSupabase(input: {
  fetcher: Fetcher;
  token: string;
  orgSlug: string;
  month: string;
  planUsdOverride?: number | null;
}): Promise<RawReading> {
  const headers = { Authorization: `Bearer ${input.token}`, Accept: "application/json" };
  const base = "https://api.supabase.com/v1";
  const get = async (path: string) => {
    const response = await input.fetcher(`${base}${path}`, { headers });
    if (response.status === 401 || response.status === 403) {
      throw new InfraBillingError(`supabase_${response.status}`);
    }
    if (!response.ok) throw new InfraBillingError(`supabase_http_${response.status}`);
    return response.json();
  };
  const plan = parseSupabaseOrgPlan(
    await get(`/organizations/${encodeURIComponent(input.orgSlug)}`),
  );
  const planUsd = input.planUsdOverride ?? SUPABASE_DEFAULT_PLAN_USD[plan];
  if (planUsd === undefined) throw new InfraBillingError("supabase_plan_unknown");
  const refs = parseSupabaseProjects(await get("/projects"), input.orgSlug);
  let addonsCents = 0;
  const perProject: Record<string, number> = {};
  for (const ref of refs) {
    const parsed = parseSupabaseAddons(
      await get(`/projects/${encodeURIComponent(ref)}/billing/addons`),
    );
    perProject[ref] = parsed.usdCents;
    addonsCents += parsed.usdCents;
  }
  return {
    supplier_key: "infra_supabase",
    competence_month: input.month,
    currency: "USD",
    original_cents: toCents(planUsd) + addonsCents,
    detail: {
      source: "plan_plus_addons",
      plan,
      planUsdCents: toCents(planUsd),
      addonsUsdCents: perProject,
    },
  };
}

// ── Contabo ─────────────────────────────────────────────────────────────────────────────────
export type ContaboPrices = Record<string, { amount: number; currency: Currency }>;

export function parseContaboToken(body: unknown): string {
  if (!isObject(body) || typeof body.access_token !== "string" || !body.access_token) {
    throw new InfraBillingError("contabo_unexpected_response");
  }
  return body.access_token;
}

export function parseContaboInstances(body: unknown): {
  instances: { id: string; productId: string; status: string }[];
  totalPages: number;
} {
  if (!isObject(body) || !Array.isArray(body.data))
    throw new InfraBillingError("contabo_unexpected_response");
  const instances = body.data.filter(isObject).map((item) => ({
    id: String(item.instanceId ?? ""),
    productId: typeof item.productId === "string" ? item.productId : "",
    status: typeof item.status === "string" ? item.status : "",
  }));
  const pagination = isObject(body._pagination) ? body._pagination : {};
  return { instances, totalPages: Math.max(1, num(pagination.totalPages)) };
}

/** Soma o valor mensal das instâncias ativas pelos preços cadastrados; produto sem preço fica em `unpriced`. */
export function priceContaboInstances(
  instances: readonly { productId: string; status: string }[],
  prices: ContaboPrices,
): { currency: Currency; cents: number; counted: number; unpriced: string[] } {
  let cents = 0;
  let counted = 0;
  let currency: Currency | null = null;
  const unpriced = new Set<string>();
  for (const instance of instances) {
    if (/^(cancelled|uninstalled|deleted)$/i.test(instance.status)) continue;
    const price = prices[instance.productId];
    if (!price || !(price.amount > 0)) {
      unpriced.add(instance.productId || "unknown");
      continue;
    }
    if (currency && currency !== price.currency)
      throw new InfraBillingError("contabo_mixed_currency");
    currency = price.currency;
    cents += toCents(price.amount);
    counted += 1;
  }
  return { currency: currency ?? "EUR", cents, counted, unpriced: [...unpriced].sort() };
}

export function sanitizeContaboPrices(raw: unknown): ContaboPrices {
  const prices: ContaboPrices = {};
  if (!isObject(raw)) return prices;
  for (const [productId, value] of Object.entries(raw)) {
    if (!isObject(value)) continue;
    const currency = value.currency;
    if ((currency === "EUR" || currency === "USD" || currency === "BRL") && num(value.amount) > 0) {
      prices[productId] = { amount: num(value.amount), currency };
    }
  }
  return prices;
}

export async function collectContabo(input: {
  fetcher: Fetcher;
  clientId: string;
  clientSecret: string;
  apiUser: string;
  apiPassword: string;
  prices: ContaboPrices;
  month: string;
  requestId: () => string;
}): Promise<RawReading> {
  const tokenResponse = await input.fetcher(
    "https://auth.contabo.com/auth/realms/contabo/protocol/openid-connect/token",
    {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({
        grant_type: "password",
        client_id: input.clientId,
        client_secret: input.clientSecret,
        username: input.apiUser,
        password: input.apiPassword,
      }).toString(),
    },
  );
  if (!tokenResponse.ok) throw new InfraBillingError(`contabo_auth_${tokenResponse.status}`);
  const token = parseContaboToken(await tokenResponse.json());

  const all: { id: string; productId: string; status: string }[] = [];
  let totalPages = 1;
  for (let page = 1; page <= totalPages && page <= 20; page += 1) {
    const response = await input.fetcher(
      `https://api.contabo.com/v1/compute/instances?page=${page}&size=100`,
      {
        headers: {
          Authorization: `Bearer ${token}`,
          "x-request-id": input.requestId(),
          Accept: "application/json",
        },
      },
    );
    if (!response.ok) throw new InfraBillingError(`contabo_http_${response.status}`);
    const parsed = parseContaboInstances(await response.json());
    all.push(...parsed.instances);
    totalPages = parsed.totalPages;
  }
  const priced = priceContaboInstances(all, input.prices);
  return {
    supplier_key: "infra_contabo",
    competence_month: input.month,
    currency: priced.currency,
    original_cents: priced.cents,
    detail: {
      source: "instances_x_product_price",
      instances: all.length,
      priced: priced.counted,
      unpricedProducts: priced.unpriced,
    },
  };
}

// ── Câmbio (PTAX do BCB) ────────────────────────────────────────────────────────────────────
/** Última cotação de venda do dia; null quando não há boletim (fim de semana, feriado). */
export function parsePtax(body: unknown): number | null {
  if (!isObject(body) || !Array.isArray(body.value) || body.value.length === 0) return null;
  const last = body.value[body.value.length - 1];
  const rate = isObject(last) ? num(last.cotacaoVenda) : 0;
  return rate > 0 ? rate : null;
}

function ptaxDate(date: Date): string {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone: "America/Sao_Paulo",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(date);
  const pick = (type: string) => parts.find((p) => p.type === type)?.value ?? "";
  return `${pick("month")}-${pick("day")}-${pick("year")}`;
}

/** PTAX do dia; sem boletim, volta até 7 dias. */
export async function fetchPtax(
  fetcher: Fetcher,
  currency: "USD" | "EUR",
  now: Date,
): Promise<number> {
  for (let back = 0; back <= 7; back += 1) {
    const day = new Date(now.getTime() - back * 86_400_000);
    const url =
      "https://olinda.bcb.gov.br/olinda/servico/PTAX/versao/v1/odata/CotacaoMoedaDia(moeda=@moeda,dataCotacao=@dataCotacao)" +
      `?@moeda='${currency}'&@dataCotacao='${ptaxDate(day)}'&$top=10&$format=json`;
    const response = await fetcher(url, { headers: { Accept: "application/json" } });
    if (!response.ok) throw new InfraBillingError(`ptax_http_${response.status}`);
    const rate = parsePtax(await response.json());
    if (rate) return rate;
  }
  throw new InfraBillingError("ptax_unavailable");
}
