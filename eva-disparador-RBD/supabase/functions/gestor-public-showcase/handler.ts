// Vitrine pública de veículos (site do lojista). Lógica sem dependências do
// runtime para rodar nos testes; o index.ts liga o service_role e o Storage.

export const PHOTO_BUCKET = "gestor-vehicle-photos";
export const PHOTO_URL_SECONDS = 60 * 60;
export const CACHE_SECONDS = 120;
export const MAX_ITEMS = 120;

export const ALLOWED_ORIGINS = [
  "https://celomarautomoveis.com",
  "https://www.celomarautomoveis.com",
];

const LOCAL_ORIGIN = /^http:\/\/(localhost|127\.0\.0\.1|\[::1\])(:\d{1,5})?$/;
const SLUG = /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/;

export interface ShowcaseRow {
  public_id: string;
  make: string;
  model: string;
  version: string | null;
  manufacture_year: number;
  model_year: number;
  color: string | null;
  fuel: string | null;
  mileage: number;
  listed_price_cents: number | string;
  cover_photo_path: string | null;
}

export interface ShowcaseVehicle {
  id: string;
  title: string;
  make: string;
  model: string;
  version: string | null;
  manufactureYear: number;
  modelYear: number;
  color: string | null;
  fuel: string | null;
  mileageKm: number;
  priceCents: number;
  photoUrl: string | null;
}

/**
 * Só tenants que pediram site público aparecem na vitrine. Sem esta lista,
 * qualquer parceiro com o módulo vehicle_sales teria o estoque exposto.
 * O index.ts pode sobrescrever pela variável GESTOR_PUBLIC_SHOWCASE_TENANTS.
 */
export const DEFAULT_SHOWCASE_TENANTS = ["celomar-patrimonio"];

/** Segundos que uma vitrine montada fica em memória no worker. */
export const SERVER_CACHE_SECONDS = 90;

export function parseAllowedTenants(value: string | undefined | null): Set<string> {
  const list = (value ?? "")
    .split(",")
    .map((item) => item.trim().toLowerCase())
    .filter((item) => SLUG.test(item));
  return new Set(list.length ? list : DEFAULT_SHOWCASE_TENANTS);
}

export interface ShowcaseCacheEntry {
  body: Record<string, unknown>;
  expiresAt: number;
}

export interface ShowcaseDeps {
  loadShowcase(slug: string, maxItems: number): Promise<ShowcaseRow[]>;
  signPhotos(paths: string[], seconds: number): Promise<Map<string, string>>;
  now?: () => Date;
  log?: (message: string, detail: Record<string, unknown>) => void;
  /** Tenants com site público. Padrão: DEFAULT_SHOWCASE_TENANTS. */
  allowedTenants?: ReadonlySet<string>;
  /** Cache em memória por tenant; ausente nos testes que não o usam. */
  cache?: Map<string, ShowcaseCacheEntry>;
}

export function allowedOrigin(origin: string | null): string | null {
  if (!origin) return null;
  if (ALLOWED_ORIGINS.includes(origin)) return origin;
  if (LOCAL_ORIGIN.test(origin)) return origin;
  return null;
}

export function corsHeadersFor(origin: string | null): Record<string, string> {
  const headers: Record<string, string> = {
    vary: "Origin",
    "access-control-allow-methods": "GET, OPTIONS",
    "access-control-allow-headers": "content-type, x-client-info, apikey, authorization",
    "access-control-max-age": "86400",
  };
  const allowed = allowedOrigin(origin);
  if (allowed) headers["access-control-allow-origin"] = allowed;
  return headers;
}

export function parseSlug(value: string | null): string | null {
  const slug = (value ?? "").trim().toLowerCase();
  return SLUG.test(slug) ? slug : null;
}

function cleanText(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const text = value.trim();
  return text ? text : null;
}

export function toVehicle(row: ShowcaseRow, photoUrl: string | null): ShowcaseVehicle {
  const make = cleanText(row.make) ?? "";
  const model = cleanText(row.model) ?? "";
  const version = cleanText(row.version);
  return {
    id: String(row.public_id),
    title: [make, model, version].filter(Boolean).join(" "),
    make,
    model,
    version,
    manufactureYear: Number(row.manufacture_year),
    modelYear: Number(row.model_year),
    color: cleanText(row.color),
    fuel: cleanText(row.fuel),
    mileageKm: Number(row.mileage),
    priceCents: Number(row.listed_price_cents),
    photoUrl,
  };
}

function json(
  body: unknown,
  status: number,
  origin: string | null,
  extra: Record<string, string> = {},
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...corsHeadersFor(origin),
      "content-type": "application/json; charset=utf-8",
      "x-content-type-options": "nosniff",
      ...extra,
    },
  });
}

export async function handleShowcaseRequest(
  request: Request,
  deps: ShowcaseDeps,
): Promise<Response> {
  const origin = request.headers.get("origin");
  const requestId = request.headers.get("x-request-id") ?? crypto.randomUUID();

  if (request.method === "OPTIONS") {
    return new Response(null, { status: 204, headers: corsHeadersFor(origin) });
  }
  if (request.method !== "GET") {
    return json({ error: { code: "METHOD_NOT_ALLOWED", requestId } }, 405, origin, {
      allow: "GET, OPTIONS",
      "cache-control": "no-store",
    });
  }

  const url = new URL(request.url);
  const slug = parseSlug(url.searchParams.get("tenant"));
  if (!slug) {
    return json(
      {
        error: {
          code: "INVALID_TENANT",
          message: "Informe o parâmetro tenant.",
          requestId,
        },
      },
      422,
      origin,
      { "cache-control": "no-store" },
    );
  }

  const allowed = deps.allowedTenants ?? new Set(DEFAULT_SHOWCASE_TENANTS);
  if (!allowed.has(slug)) {
    // Mesma resposta para tenant inexistente ou sem site público.
    return json(
      { error: { code: "NOT_FOUND", message: "Vitrine não encontrada.", requestId } },
      404,
      origin,
      { "cache-control": "no-store" },
    );
  }

  const cacheHeaders = {
    // Cache curto: bem menor que a validade das URLs assinadas das fotos.
    "cache-control": `public, max-age=${CACHE_SECONDS}, s-maxage=${CACHE_SECONDS}, stale-while-revalidate=60`,
  };
  const nowMs = (deps.now ?? (() => new Date()))().getTime();
  const cached = deps.cache?.get(slug);
  if (cached && cached.expiresAt > nowMs) {
    return json(cached.body, 200, origin, cacheHeaders);
  }

  try {
    const rows = await deps.loadShowcase(slug, MAX_ITEMS);
    const paths = [
      ...new Set(rows.map((row) => row.cover_photo_path).filter((p): p is string => !!p)),
    ];
    let signed = new Map<string, string>();
    if (paths.length) {
      try {
        signed = await deps.signPhotos(paths, PHOTO_URL_SECONDS);
      } catch (error) {
        // Sem foto o anúncio continua útil: segue sem URL em vez de falhar.
        deps.log?.("public-showcase: falha ao assinar fotos", {
          requestId,
          error: error instanceof Error ? error.message : String(error),
        });
      }
    }
    const vehicles = rows.map((row) =>
      toVehicle(row, row.cover_photo_path ? (signed.get(row.cover_photo_path) ?? null) : null),
    );
    const body = {
      tenant: slug,
      generatedAt: new Date(nowMs).toISOString(),
      photoUrlExpiresInSeconds: PHOTO_URL_SECONDS,
      count: vehicles.length,
      vehicles,
    };
    deps.cache?.set(slug, { body, expiresAt: nowMs + SERVER_CACHE_SECONDS * 1000 });
    return json(body, 200, origin, cacheHeaders);
  } catch (error) {
    deps.log?.("public-showcase: falha ao ler a vitrine", {
      requestId,
      error: error instanceof Error ? error.message : String(error),
    });
    return json(
      {
        error: {
          code: "INTERNAL_ERROR",
          message: "Não foi possível carregar a vitrine.",
          requestId,
        },
      },
      500,
      origin,
      { "cache-control": "no-store" },
    );
  }
}
