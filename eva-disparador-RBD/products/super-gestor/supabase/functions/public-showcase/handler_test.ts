import {
  allowedOrigin,
  DEFAULT_SHOWCASE_TENANTS,
  parseAllowedTenants,
  SERVER_CACHE_SECONDS,
  type ShowcaseCacheEntry,
  CACHE_SECONDS,
  handleShowcaseRequest,
  parseSlug,
  PHOTO_URL_SECONDS,
  type ShowcaseDeps,
  type ShowcaseRow,
} from "./handler.ts";

function assert(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message);
}

function assertEquals(actual: unknown, expected: unknown, label = "valor") {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a !== e) throw new Error(`${label}: esperado ${e}, recebido ${a}.`);
}

const BASE = "https://ref.supabase.co/functions/v1/public-showcase";
const SITE = "https://celomarautomoveis.com";

const ROWS: ShowcaseRow[] = [
  {
    public_id: "00000000-0000-4000-8000-0000000000a1",
    make: "Chevrolet",
    model: "Onix",
    version: "LT 1.0",
    manufacture_year: 2022,
    model_year: 2023,
    color: "Prata",
    fuel: "Flex",
    mileage: 31000,
    listed_price_cents: "7290000",
    cover_photo_path: "org/a1/capa.webp",
  },
  {
    public_id: "00000000-0000-4000-8000-0000000000a2",
    make: "Fiat",
    model: "Mobi",
    version: null,
    manufacture_year: 2021,
    model_year: 2021,
    color: " ",
    fuel: null,
    mileage: 50000,
    listed_price_cents: 4590000,
    cover_photo_path: null,
  },
];

function deps(overrides: Partial<ShowcaseDeps> = {}) {
  const calls = { load: [] as string[], sign: [] as Array<[string[], number]> };
  const value: ShowcaseDeps = {
    async loadShowcase(slug) {
      calls.load.push(slug);
      return ROWS;
    },
    async signPhotos(paths, seconds) {
      calls.sign.push([paths, seconds]);
      return new Map(paths.map((p) => [p, `https://signed.example/${p}?token=t`]));
    },
    now: () => new Date("2026-10-18T12:00:00Z"),
    log: () => {},
    ...overrides,
  };
  return { value, calls };
}

function get(query: string, origin: string | null = SITE, method = "GET") {
  const headers = new Headers();
  if (origin) headers.set("origin", origin);
  return new Request(`${BASE}${query}`, { method, headers });
}

Deno.test("CORS só para o site do Celomar e localhost", () => {
  assertEquals(allowedOrigin("https://celomarautomoveis.com"), "https://celomarautomoveis.com");
  assertEquals(
    allowedOrigin("https://www.celomarautomoveis.com"),
    "https://www.celomarautomoveis.com",
  );
  assertEquals(allowedOrigin("http://localhost:5800"), "http://localhost:5800");
  assertEquals(allowedOrigin("http://127.0.0.1:5173"), "http://127.0.0.1:5173");
  assertEquals(allowedOrigin("http://localhost"), "http://localhost");
  assertEquals(allowedOrigin("http://celomarautomoveis.com"), null);
  assertEquals(allowedOrigin("https://celomarautomoveis.com.evil.com"), null);
  assertEquals(allowedOrigin("https://evil.com"), null);
  assertEquals(allowedOrigin("http://localhost.evil.com"), null);
  assertEquals(allowedOrigin(null), null);
});

Deno.test("slug do tenant é validado", () => {
  assertEquals(parseSlug("celomar-patrimonio"), "celomar-patrimonio");
  assertEquals(parseSlug(" Celomar-Patrimonio "), "celomar-patrimonio");
  assertEquals(parseSlug(""), null);
  assertEquals(parseSlug(null), null);
  assertEquals(parseSlug("-x"), null);
  assertEquals(parseSlug("a;drop"), null);
  assertEquals(parseSlug("a".repeat(64)), null);
});

Deno.test("GET devolve a vitrine com fotos assinadas e cache curto", async () => {
  const { value, calls } = deps();
  const response = await handleShowcaseRequest(get("?tenant=celomar-patrimonio"), value);
  assertEquals(response.status, 200, "status");
  assertEquals(response.headers.get("access-control-allow-origin"), SITE, "origem");
  assertEquals(response.headers.get("vary"), "Origin", "vary");
  const cache = response.headers.get("cache-control") ?? "";
  assert(cache.includes(`max-age=${CACHE_SECONDS}`), `cache-control: ${cache}`);
  assert(CACHE_SECONDS * 2 < PHOTO_URL_SECONDS, "cache menor que a validade das fotos");
  assertEquals(calls.load, ["celomar-patrimonio"], "slug consultado");
  assertEquals(calls.sign, [[["org/a1/capa.webp"], 3600]], "fotos assinadas por 1 hora");

  const body = (await response.json()) as {
    tenant: string;
    count: number;
    generatedAt: string;
    vehicles: Array<Record<string, unknown>>;
  };
  assertEquals(body.tenant, "celomar-patrimonio");
  assertEquals(body.count, 2);
  assertEquals(body.generatedAt, "2026-10-18T12:00:00.000Z");
  assertEquals(body.vehicles[0], {
    id: "00000000-0000-4000-8000-0000000000a1",
    title: "Chevrolet Onix LT 1.0",
    make: "Chevrolet",
    model: "Onix",
    version: "LT 1.0",
    manufactureYear: 2022,
    modelYear: 2023,
    color: "Prata",
    fuel: "Flex",
    mileageKm: 31000,
    priceCents: 7290000,
    photoUrl: "https://signed.example/org/a1/capa.webp?token=t",
  });
  assertEquals(body.vehicles[1].title, "Fiat Mobi");
  assertEquals(body.vehicles[1].color, null, "cor em branco vira nula");
  assertEquals(body.vehicles[1].photoUrl, null, "sem capa");
  assert(!JSON.stringify(body).includes('capa.webp"'), "caminho cru do bucket não sai sozinho");
});

Deno.test("resposta nunca leva campos fora do contrato", async () => {
  const { value } = deps({
    async loadShowcase() {
      return [
        {
          ...ROWS[0],
          plate_masked: "***9Z25",
          minimum_price_cents: 6990000,
          purchase_price_cents: 5000000,
        } as unknown as ShowcaseRow,
      ];
    },
  });
  const response = await handleShowcaseRequest(get("?tenant=celomar-patrimonio"), value);
  const text = await response.text();
  for (const forbidden of ["plate", "9Z25", "minimum", "6990000", "purchase", "cover_photo_path"]) {
    assert(!text.includes(forbidden), `resposta contém ${forbidden}`);
  }
});

Deno.test("estoque vazio devolve lista vazia sem assinar fotos", async () => {
  const { value, calls } = deps({ loadShowcase: async () => [] });
  const response = await handleShowcaseRequest(get("?tenant=celomar-patrimonio"), value);
  assertEquals(response.status, 200);
  const body = (await response.json()) as { count: number; vehicles: unknown[] };
  assertEquals(body.count, 0);
  assertEquals(body.vehicles, []);
  assertEquals(calls.sign.length, 0, "sem chamada ao Storage");
});

Deno.test("falha ao assinar fotos não derruba a vitrine", async () => {
  const { value } = deps({
    signPhotos: async () => {
      throw new Error("storage fora");
    },
  });
  const response = await handleShowcaseRequest(get("?tenant=celomar-patrimonio"), value);
  assertEquals(response.status, 200);
  const body = (await response.json()) as { vehicles: Array<{ photoUrl: string | null }> };
  assertEquals(
    body.vehicles.map((v) => v.photoUrl),
    [null, null],
  );
});

Deno.test("erro do banco vira 500 genérico sem cache", async () => {
  const { value } = deps({
    loadShowcase: async () => {
      throw new Error("relation secret_table does not exist");
    },
  });
  const response = await handleShowcaseRequest(get("?tenant=celomar-patrimonio"), value);
  assertEquals(response.status, 500);
  assertEquals(response.headers.get("cache-control"), "no-store");
  const text = await response.text();
  assert(!text.includes("secret_table"), "não vaza o erro interno");
  assert(text.includes("INTERNAL_ERROR"), "código genérico");
});

Deno.test("tenant ausente ou inválido é 422", async () => {
  const { value, calls } = deps();
  assertEquals((await handleShowcaseRequest(get(""), value)).status, 422);
  assertEquals((await handleShowcaseRequest(get("?tenant=%27%3B--"), value)).status, 422);
  assertEquals(calls.load.length, 0, "não consulta o banco");
});

Deno.test("preflight e métodos", async () => {
  const { value } = deps();
  const preflight = await handleShowcaseRequest(get("?tenant=x", SITE, "OPTIONS"), value);
  assertEquals(preflight.status, 204);
  assertEquals(preflight.headers.get("access-control-allow-origin"), SITE);
  assertEquals(preflight.headers.get("access-control-allow-methods"), "GET, OPTIONS");

  const evil = await handleShowcaseRequest(get("?tenant=x", "https://evil.com", "OPTIONS"), value);
  assertEquals(evil.headers.get("access-control-allow-origin"), null, "origem estranha sem CORS");

  const post = await handleShowcaseRequest(get("?tenant=x", SITE, "POST"), value);
  assertEquals(post.status, 405);
});

Deno.test("chamada sem Origin (curl, servidor) funciona sem cabeçalho CORS", async () => {
  const { value } = deps();
  const response = await handleShowcaseRequest(get("?tenant=celomar-patrimonio", null), value);
  assertEquals(response.status, 200);
  assertEquals(response.headers.get("access-control-allow-origin"), null);
});

Deno.test("tenant sem site público não aparece (404, sem consultar o banco)", async () => {
  const { value, calls } = deps();
  const response = await handleShowcaseRequest(get("?tenant=outra-loja"), value);
  assertEquals(response.status, 404);
  assertEquals(response.headers.get("cache-control"), "no-store");
  assertEquals(calls.load.length, 0, "não consulta o banco");
});

Deno.test("lista de tenants vem da variável e cai no padrão se vazia", () => {
  assertEquals([...parseAllowedTenants("loja-a, LOJA-B ,;drop")], ["loja-a", "loja-b"]);
  assertEquals([...parseAllowedTenants("")], DEFAULT_SHOWCASE_TENANTS);
  assertEquals([...parseAllowedTenants(undefined)], DEFAULT_SHOWCASE_TENANTS);
});

Deno.test("cache em memória evita nova consulta até expirar", async () => {
  const { value, calls } = deps();
  let now = Date.parse("2026-10-19T12:00:00Z");
  const cache = new Map<string, ShowcaseCacheEntry>();
  const withCache = { ...value, cache, now: () => new Date(now) };
  assertEquals(
    (await handleShowcaseRequest(get("?tenant=celomar-patrimonio"), withCache)).status,
    200,
  );
  assertEquals(
    (await handleShowcaseRequest(get("?tenant=celomar-patrimonio"), withCache)).status,
    200,
  );
  assertEquals(calls.load.length, 1, "segunda chamada vem do cache");
  now += (SERVER_CACHE_SECONDS + 1) * 1000;
  await handleShowcaseRequest(get("?tenant=celomar-patrimonio"), withCache);
  assertEquals(calls.load.length, 2, "depois de expirar consulta de novo");
});
