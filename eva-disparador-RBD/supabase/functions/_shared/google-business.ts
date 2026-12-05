// MobiPedidos x Google Business Profile: lógica pura (link de pedido, horário, feriado, avaliações)
// e chamadas HTTP finas. Sem env aqui: a Edge passa as credenciais. Nada é logado com token ou corpo.
// As APIs de Place Actions (Order with Google) e Reviews dependem da aprovação do Google ao parceiro.

export const MOBIPEDIDOS_STORE_BASE_URL = "https://pedidos.yattatecnologia.com/store/";
export const GOOGLE_SCOPE = "https://www.googleapis.com/auth/business.manage";
export const GOOGLE_AUTH_URL = "https://accounts.google.com/o/oauth2/v2/auth";
const GOOGLE_TOKEN_URL = "https://oauth2.googleapis.com/token";
const ACCOUNTS_API = "https://mybusinessaccountmanagement.googleapis.com/v1";
const INFO_API = "https://mybusinessbusinessinformation.googleapis.com/v1";
const PLACE_ACTIONS_API = "https://mybusinessplaceactions.googleapis.com/v1";
const REVIEWS_API = "https://mybusiness.googleapis.com/v4";

export type Fetcher = (url: string, init: RequestInit) => Promise<Response>;

type Json = Record<string, unknown>;
const asJson = (value: unknown): Json =>
  value && typeof value === "object" ? (value as Json) : {};

export class GoogleBusinessError extends Error {
  constructor(public readonly code: string) {
    super(code);
  }
}

// ── Link de pedido por loja, com UTM de origem Google ──────────────────────────────────────
export type LinkPurpose = "order" | "menu";

export function buildStoreLink(slug: string, purpose: LinkPurpose): string {
  if (!/^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(slug)) throw new GoogleBusinessError("invalid_slug");
  const params = new URLSearchParams({
    utm_source: "google",
    utm_medium: "organic",
    utm_campaign: purpose === "order" ? "order_with_google" : "google_menu",
    utm_content: slug,
  });
  return `${MOBIPEDIDOS_STORE_BASE_URL}${slug}?${params.toString()}`;
}

// ── Horário e feriado ──────────────────────────────────────────────────────────────────────
export type HourRow = {
  day_of_week: number;
  is_closed: boolean;
  opens_at: string | null;
  closes_at: string | null;
};
export type SpecialDay = {
  day: string;
  closed: boolean;
  opens_at: string | null;
  closes_at: string | null;
};

const DAYS = [
  "SUNDAY",
  "MONDAY",
  "TUESDAY",
  "WEDNESDAY",
  "THURSDAY",
  "FRIDAY",
  "SATURDAY",
] as const;

function timeOfDay(value: string | null): { hours: number; minutes: number } {
  const match = /^(\d{2}):(\d{2})/.exec(value ?? "");
  if (!match) throw new GoogleBusinessError("invalid_time");
  return { hours: Number(match[1]), minutes: Number(match[2]) };
}

export function buildRegularHours(rows: HourRow[]) {
  const periods = rows
    .filter((row) => !row.is_closed && row.opens_at && row.closes_at)
    .map((row) => {
      const open = timeOfDay(row.opens_at);
      const close = timeOfDay(row.closes_at);
      const overnight =
        close.hours * 60 + close.minutes <= open.hours * 60 + open.minutes &&
        !(close.hours === 24 && close.minutes === 0);
      return {
        openDay: DAYS[row.day_of_week],
        openTime: open,
        closeDay: DAYS[overnight ? (row.day_of_week + 1) % 7 : row.day_of_week],
        closeTime: close,
      };
    });
  return { periods };
}

function dateParts(day: string) {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(day);
  if (!match) throw new GoogleBusinessError("invalid_date");
  return { year: Number(match[1]), month: Number(match[2]), day: Number(match[3]) };
}

// Fechado no feriado => período `closed`; horário próprio => período com openTime/closeTime.
export function buildSpecialHours(days: SpecialDay[]) {
  return {
    specialHourPeriods: days.map((d) => ({
      startDate: dateParts(d.day),
      endDate: dateParts(d.day),
      closed: d.closed,
      ...(d.closed ? {} : { openTime: timeOfDay(d.opens_at), closeTime: timeOfDay(d.closes_at) }),
    })),
  };
}

// Feriados nacionais fixos + Sexta-feira Santa e Corpus Christi (derivados da Páscoa), para sugerir ao lojista.
export function nationalHolidays(year: number): { day: string; label: string }[] {
  const a = year % 19;
  const b = Math.floor(year / 100);
  const c = year % 100;
  const d = Math.floor(b / 4);
  const e = b % 4;
  const f = Math.floor((b + 8) / 25);
  const g = Math.floor((b - f + 1) / 3);
  const h = (19 * a + b - d - g + 15) % 30;
  const i = Math.floor(c / 4);
  const k = c % 4;
  const l = (32 + 2 * e + 2 * i - h - k) % 7;
  const m = Math.floor((a + 11 * h + 22 * l) / 451);
  const month = Math.floor((h + l - 7 * m + 114) / 31);
  const dayOfMonth = ((h + l - 7 * m + 114) % 31) + 1;
  const easter = Date.UTC(year, month - 1, dayOfMonth);
  const shift = (days: number) => new Date(easter + days * 86_400_000).toISOString().slice(0, 10);
  const fixed = (mm: string, dd: string) => `${year}-${mm}-${dd}`;
  return [
    { day: fixed("01", "01"), label: "Confraternização Universal" },
    { day: shift(-2), label: "Sexta-feira Santa" },
    { day: fixed("04", "21"), label: "Tiradentes" },
    { day: fixed("05", "01"), label: "Dia do Trabalho" },
    { day: shift(60), label: "Corpus Christi" },
    { day: fixed("09", "07"), label: "Independência" },
    { day: fixed("10", "12"), label: "Nossa Senhora Aparecida" },
    { day: fixed("11", "02"), label: "Finados" },
    { day: fixed("11", "15"), label: "Proclamação da República" },
    { day: fixed("11", "20"), label: "Consciência Negra" },
    { day: fixed("12", "25"), label: "Natal" },
  ].sort((x, y) => x.day.localeCompare(y.day));
}

// ── Avaliações ─────────────────────────────────────────────────────────────────────────────
const STARS: Record<string, number> = { ONE: 1, TWO: 2, THREE: 3, FOUR: 4, FIVE: 5 };

export type ReviewRow = {
  external_review_id: string;
  rating: number;
  reviewer_name: string | null;
  comment: string | null;
  reviewed_at: string;
  reply_text: string | null;
  replied_at: string | null;
};

export function mapGoogleReviews(raw: unknown): ReviewRow[] {
  const list = (raw as { reviews?: unknown[] } | null)?.reviews;
  if (!Array.isArray(list)) return [];
  const rows: ReviewRow[] = [];
  for (const item of list) {
    const r = asJson(item);
    const reviewer = asJson(r.reviewer);
    const reply = asJson(r.reviewReply);
    const rating = STARS[String(r.starRating)];
    if (!r.reviewId || !rating || !r.createTime) continue;
    rows.push({
      external_review_id: String(r.reviewId).slice(0, 300),
      rating,
      reviewer_name: reviewer.displayName ? String(reviewer.displayName).slice(0, 120) : null,
      comment: r.comment ? String(r.comment).slice(0, 4000) : null,
      reviewed_at: String(r.createTime),
      reply_text: reply.comment ? String(reply.comment).slice(0, 4000) : null,
      replied_at: reply.updateTime ? String(reply.updateTime) : null,
    });
  }
  return rows;
}

// ── HTTP ───────────────────────────────────────────────────────────────────────────────────
export type OAuthClient = { clientId: string; clientSecret: string; redirectUri: string };

export function buildAuthUrl(client: OAuthClient, state: string): string {
  const params = new URLSearchParams({
    client_id: client.clientId,
    redirect_uri: client.redirectUri,
    response_type: "code",
    scope: GOOGLE_SCOPE,
    access_type: "offline",
    prompt: "consent",
    include_granted_scopes: "true",
    state,
  });
  return `${GOOGLE_AUTH_URL}?${params.toString()}`;
}

async function tokenRequest(fetcher: Fetcher, body: Record<string, string>) {
  const response = await fetcher(GOOGLE_TOKEN_URL, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams(body).toString(),
  });
  const json = (await response.json().catch(() => ({}))) as Record<string, unknown>;
  if (!response.ok) {
    throw new GoogleBusinessError(
      json.error === "invalid_grant" ? "invalid_grant" : "token_http_error",
    );
  }
  return json;
}

export async function exchangeCode(fetcher: Fetcher, client: OAuthClient, code: string) {
  const json = await tokenRequest(fetcher, {
    code,
    client_id: client.clientId,
    client_secret: client.clientSecret,
    redirect_uri: client.redirectUri,
    grant_type: "authorization_code",
  });
  if (typeof json.refresh_token !== "string")
    throw new GoogleBusinessError("refresh_token_missing");
  return { refreshToken: json.refresh_token, accessToken: String(json.access_token ?? "") };
}

export async function refreshAccessToken(
  fetcher: Fetcher,
  client: OAuthClient,
  refreshToken: string,
) {
  const json = await tokenRequest(fetcher, {
    refresh_token: refreshToken,
    client_id: client.clientId,
    client_secret: client.clientSecret,
    grant_type: "refresh_token",
  });
  if (typeof json.access_token !== "string") throw new GoogleBusinessError("token_http_error");
  return json.access_token;
}

async function api(
  fetcher: Fetcher,
  accessToken: string,
  method: string,
  url: string,
  body?: unknown,
) {
  const response = await fetcher(url, {
    method,
    headers: { Authorization: `Bearer ${accessToken}`, "Content-Type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  if (response.status === 401 || response.status === 403)
    throw new GoogleBusinessError("google_forbidden");
  if (response.status === 429) throw new GoogleBusinessError("google_rate_limited");
  if (!response.ok) throw new GoogleBusinessError(`google_http_${response.status}`);
  return asJson(await response.json().catch(() => ({})));
}

// Depois do OAuth: se a conta tem exatamente um local, a conexão já nasce completa.
export async function discoverSingleLocation(fetcher: Fetcher, accessToken: string) {
  const accounts = (await api(fetcher, accessToken, "GET", `${ACCOUNTS_API}/accounts`)).accounts;
  if (!Array.isArray(accounts) || accounts.length !== 1) return { account: null, location: null };
  const account = String(accounts[0].name);
  const locations = (
    await api(
      fetcher,
      accessToken,
      "GET",
      `${INFO_API}/${account}/locations?readMask=name&pageSize=2`,
    )
  ).locations;
  if (!Array.isArray(locations) || locations.length !== 1) return { account, location: null };
  return { account, location: String(locations[0].name) };
}

export type SyncTarget = {
  restaurant_id: string;
  slug: string;
  google_account_name: string | null;
  google_location_name: string;
  phone: string | null;
  sync_hours: boolean;
  sync_phone: boolean;
  sync_menu_link: boolean;
  sync_order_link: boolean;
  hours: HourRow[];
  special_days: SpecialDay[];
};

// Empurra horário (com feriado), telefone e links para o perfil. Devolve só campos aplicados.
export async function pushProfile(fetcher: Fetcher, accessToken: string, target: SyncTarget) {
  const location = target.google_location_name;
  const mask: string[] = [];
  const patch: Record<string, unknown> = {};
  if (target.sync_hours) {
    patch.regularHours = buildRegularHours(target.hours);
    patch.specialHours = buildSpecialHours(target.special_days);
    mask.push("regularHours", "specialHours");
  }
  if (target.sync_phone && target.phone) {
    patch.phoneNumbers = { primaryPhone: target.phone };
    mask.push("phoneNumbers");
  }
  if (mask.length > 0) {
    await api(
      fetcher,
      accessToken,
      "PATCH",
      `${INFO_API}/${location}?updateMask=${mask.join(",")}`,
      patch,
    );
  }
  if (target.sync_menu_link) {
    await api(
      fetcher,
      accessToken,
      "PATCH",
      `${INFO_API}/${location}/attributes?attributeMask=attributes/url_menu`,
      {
        name: `${location}/attributes`,
        attributes: [
          {
            name: "attributes/url_menu",
            valueType: "URL",
            uriValues: [{ uri: buildStoreLink(target.slug, "menu") }],
          },
        ],
      },
    );
  }
  if (target.sync_order_link) await upsertOrderLink(fetcher, accessToken, location, target.slug);
}

// Botão "Pedir online" (FOOD_ORDERING): cria o link, ou atualiza se já existe o do mesmo tipo.
export async function upsertOrderLink(
  fetcher: Fetcher,
  accessToken: string,
  location: string,
  slug: string,
) {
  const uri = buildStoreLink(slug, "order");
  const existing = (
    await api(fetcher, accessToken, "GET", `${PLACE_ACTIONS_API}/${location}/placeActionLinks`)
  ).placeActionLinks;
  const current = Array.isArray(existing)
    ? existing
        .map(asJson)
        .find((l) => l.placeActionType === "FOOD_ORDERING" && l.providerType === "MERCHANT")
    : null;
  if (current?.uri === uri) return;
  if (typeof current?.name === "string") {
    await api(
      fetcher,
      accessToken,
      "PATCH",
      `${PLACE_ACTIONS_API}/${current.name}?updateMask=uri`,
      { uri },
    );
    return;
  }
  await api(fetcher, accessToken, "POST", `${PLACE_ACTIONS_API}/${location}/placeActionLinks`, {
    uri,
    placeActionType: "FOOD_ORDERING",
    isPreferred: true,
  });
}

export async function pullReviews(
  fetcher: Fetcher,
  accessToken: string,
  account: string,
  location: string,
) {
  const json = await api(
    fetcher,
    accessToken,
    "GET",
    `${REVIEWS_API}/${account}/${location}/reviews?pageSize=50&orderBy=updateTime desc`,
  );
  return mapGoogleReviews(json);
}

export async function replyToReview(
  fetcher: Fetcher,
  accessToken: string,
  account: string,
  location: string,
  reviewId: string,
  comment: string,
) {
  if (!/^[A-Za-z0-9_-]{1,300}$/.test(reviewId)) throw new GoogleBusinessError("invalid_review_id");
  await api(
    fetcher,
    accessToken,
    "PUT",
    `${REVIEWS_API}/${account}/${location}/reviews/${reviewId}/reply`,
    {
      comment,
    },
  );
}
