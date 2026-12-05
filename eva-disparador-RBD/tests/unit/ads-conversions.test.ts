import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import {
  configFromEnv,
  configuredDestinations,
  fbcFor,
  googleDateTime,
  parseRecord,
  runAdsConversionsTick,
  type FetchLike,
} from "../../supabase/functions/_shared/ads-conversions";

const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");

const H = (c: string) => c.repeat(64);
const JOB = "11111111-1111-4111-8111-111111111111";
const LEASE = "22222222-2222-4222-8222-222222222222";

const metaEnv = {
  META_CAPI_PIXEL_ID: "123456789012345",
  META_CAPI_ACCESS_TOKEN: "synthetic-meta-token-000000000",
};
const googleEnv = {
  GOOGLE_ADS_DEVELOPER_TOKEN: "synthetic-dev-token",
  GOOGLE_ADS_CLIENT_ID: "synthetic-client-id",
  GOOGLE_ADS_CLIENT_SECRET: "synthetic-client-secret",
  GOOGLE_ADS_REFRESH_TOKEN: "synthetic-refresh-token",
  GOOGLE_ADS_CUSTOMER_ID: "123-456-7890",
  GOOGLE_ADS_CONVERSION_ACTION_PURCHASE: "987654321",
};
const env = (values: Record<string, string>) => (name: string) => values[name];

function record(overrides: Record<string, unknown> = {}) {
  return {
    jobId: JOB,
    leaseId: LEASE,
    destination: "META",
    conversion: "Purchase",
    eventKey: "purchase:payment:pay_123",
    eventTime: "2026-10-24T15:30:00.000Z",
    valueCents: 3990,
    currency: "BRL",
    user: {
      phSha256: H("a"),
      phE164Sha256: H("b"),
      emSha256: H("c"),
      externalIdSha256: H("d"),
    },
    click: {
      fbclid: "IwAR0abcdefgh",
      gclid: "Cj0KCQjwabcdefgh",
      clickAt: "2026-10-24T15:00:00.000Z",
    },
    ...overrides,
  };
}

type Call = { url: string; headers: Record<string, string>; body: string };

function harness(records: unknown[], respond: (url: string) => { status: number; body: unknown }) {
  const rpcs: { name: string; args?: Record<string, unknown> }[] = [];
  const calls: Call[] = [];
  const service = {
    rpc: async (name: string, args?: Record<string, unknown>) => {
      rpcs.push({ name, args });
      if (name === "eva_ads_conversion_claim")
        return { data: { records, skipped: 1, deferred: 2 }, error: null };
      return { data: { status: "SUCCEEDED" }, error: null };
    },
  };
  const fetcher: FetchLike = async (url, init) => {
    calls.push({ url, headers: init.headers, body: init.body });
    const r = respond(url);
    return { status: r.status, json: async () => r.body };
  };
  return { rpcs, calls, service, fetcher };
}

describe("configuração por env (só nomes; valores criados pelo dono)", () => {
  it("sem env nenhum destino é configurado e nada é reivindicado", async () => {
    const config = configFromEnv(env({}));
    expect(configuredDestinations(config)).toEqual([]);
    const h = harness([], () => ({ status: 200, body: {} }));
    const report = await runAdsConversionsTick({ service: h.service, fetch: h.fetcher, config });
    expect(report.destinations).toEqual([]);
    expect(h.rpcs).toEqual([]);
    expect(h.calls).toEqual([]);
  });

  it("Meta exige pixel numérico e token; Google exige credenciais, conta e ação", () => {
    expect(configFromEnv(env({ ...metaEnv, META_CAPI_PIXEL_ID: "abc" })).meta).toBeUndefined();
    expect(configuredDestinations(configFromEnv(env(metaEnv)))).toEqual(["META"]);
    const google = configFromEnv(env(googleEnv)).google;
    expect(google?.customerId).toBe("1234567890");
    expect(google?.conversionActions).toEqual({ Purchase: "987654321" });
    const { GOOGLE_ADS_CONVERSION_ACTION_PURCHASE: _drop, ...noAction } = googleEnv;
    expect(configFromEnv(env(noAction)).google).toBeUndefined();
  });
});

describe("registros do claim", () => {
  it("aceita só hash SHA-256 hex e descarta valor em claro", () => {
    const parsed = parseRecord(
      record({ user: { phSha256: "+5511999990000", emSha256: "pessoa@exemplo.com.br" } }),
    );
    expect(parsed?.user).toEqual({
      phSha256: undefined,
      phE164Sha256: undefined,
      emSha256: undefined,
      externalIdSha256: undefined,
    });
    expect(parseRecord({ ...record(), jobId: "x" })).toBeNull();
    expect(parseRecord({ ...record(), conversion: "AddToCart" })).toBeNull();
  });

  it("monta o fbc a partir do fbclid e do horário do clique", () => {
    expect(fbcFor({ fbclid: "IwAR0abcdefgh", clickAt: "2026-10-24T15:00:00.000Z" })).toBe(
      `fb.1.${Date.parse("2026-10-24T15:00:00.000Z")}.IwAR0abcdefgh`,
    );
    expect(fbcFor({ fbc: "fb.1.1700000000000.abc", fbclid: "x" })).toBe("fb.1.1700000000000.abc");
  });

  it("data do Google no formato yyyy-mm-dd hh:mm:ss+00:00", () => {
    expect(googleDateTime("2026-10-24T15:30:00.000Z")).toBe("2026-10-24 15:30:00+00:00");
  });
});

describe("envio", () => {
  it("Meta: Purchase com valor em reais, só hashes e token no cabeçalho", async () => {
    const h = harness([record()], () => ({ status: 200, body: { events_received: 1 } }));
    const report = await runAdsConversionsTick({
      service: h.service,
      fetch: h.fetcher,
      config: configFromEnv(env(metaEnv)),
    });
    expect(h.rpcs[0]).toEqual({
      name: "eva_ads_conversion_claim",
      args: { p_destinations: ["META"], p_limit: 25 },
    });
    expect(h.calls).toHaveLength(1);
    expect(h.calls[0].url).toBe("https://graph.facebook.com/v21.0/123456789012345/events");
    expect(h.calls[0].url).not.toContain("access_token");
    expect(h.calls[0].headers.Authorization).toBe(`Bearer ${metaEnv.META_CAPI_ACCESS_TOKEN}`);
    const event = JSON.parse(h.calls[0].body).data[0];
    expect(event).toMatchObject({
      event_name: "Purchase",
      event_id: "purchase:payment:pay_123",
      action_source: "system_generated",
      custom_data: { value: 39.9, currency: "BRL" },
      user_data: { ph: [H("a")], em: [H("c")], external_id: [H("d")] },
    });
    expect(event.user_data.fbc).toMatch(/^fb\.1\.\d+\.IwAR0abcdefgh$/);
    expect(h.calls[0].body).not.toMatch(/@|\+55/);
    expect(report.outcomes).toEqual({ SUCCEEDED: 1 });
    expect(h.rpcs[1]).toEqual({
      name: "eva_ads_conversion_finish",
      args: { p_job_id: JOB, p_lease_id: LEASE, p_outcome: "SUCCEEDED", p_code: "meta_sent" },
    });
  });

  it("Meta com código de teste vai para o Testar eventos", async () => {
    const h = harness([record()], () => ({ status: 200, body: { events_received: 1 } }));
    await runAdsConversionsTick({
      service: h.service,
      fetch: h.fetcher,
      config: configFromEnv(env({ ...metaEnv, META_CAPI_TEST_EVENT_CODE: "TEST12345" })),
    });
    expect(JSON.parse(h.calls[0].body).test_event_code).toBe("TEST12345");
    expect(h.rpcs[1].args?.p_code).toBe("meta_test_event_sent");
  });

  it("Google: renova o OAuth uma vez e envia conversão por gclid com orderId", async () => {
    const h = harness(
      [
        record({ destination: "GOOGLE" }),
        record({ destination: "GOOGLE", eventKey: "purchase:payment:2" }),
      ],
      (url) =>
        url.startsWith("https://oauth2")
          ? { status: 200, body: { access_token: "synthetic-access" } }
          : { status: 200, body: {} },
    );
    const report = await runAdsConversionsTick({
      service: h.service,
      fetch: h.fetcher,
      config: configFromEnv(env(googleEnv)),
    });
    expect(h.calls.filter((c) => c.url.startsWith("https://oauth2"))).toHaveLength(1);
    const upload = h.calls.find((c) => c.url.includes("uploadClickConversions"))!;
    expect(upload.url).toBe(
      "https://googleads.googleapis.com/v21/customers/1234567890:uploadClickConversions",
    );
    expect(upload.headers["developer-token"]).toBe(googleEnv.GOOGLE_ADS_DEVELOPER_TOKEN);
    const body = JSON.parse(upload.body);
    expect(body.partialFailure).toBe(true);
    expect(body.conversions[0]).toEqual({
      gclid: "Cj0KCQjwabcdefgh",
      conversionAction: "customers/1234567890/conversionActions/987654321",
      conversionDateTime: "2026-10-24 15:30:00+00:00",
      orderId: "purchase:payment:pay_123",
      conversionValue: 39.9,
      currencyCode: "BRL",
      userIdentifiers: [{ hashedEmail: H("c") }, { hashedPhoneNumber: H("b") }],
    });
    expect(report.outcomes).toEqual({ SUCCEEDED: 2 });
  });

  it("Google sem ação configurada para o marco: SKIPPED, sem chamada", async () => {
    const h = harness([record({ destination: "GOOGLE", conversion: "Lead" })], (url) =>
      url.startsWith("https://oauth2")
        ? { status: 200, body: { access_token: "synthetic-access" } }
        : { status: 200, body: {} },
    );
    await runAdsConversionsTick({
      service: h.service,
      fetch: h.fetcher,
      config: configFromEnv(env(googleEnv)),
    });
    expect(h.calls.some((c) => c.url.includes("uploadClickConversions"))).toBe(false);
    expect(h.rpcs[1].args).toMatchObject({
      p_outcome: "SKIPPED",
      p_code: "google_conversion_action_missing",
    });
  });

  it.each([
    [429, "RETRY", "meta_http_429"],
    [503, "RETRY", "meta_http_503"],
    [400, "FAILED", "meta_http_400"],
  ])("Meta HTTP %i vira %s", async (status, outcome, code) => {
    const h = harness([record()], () => ({ status, body: {} }));
    await runAdsConversionsTick({
      service: h.service,
      fetch: h.fetcher,
      config: configFromEnv(env(metaEnv)),
    });
    expect(h.rpcs[1].args).toMatchObject({ p_outcome: outcome, p_code: code });
  });

  it("falha de rede é RETRY e o token nunca aparece no relatório", async () => {
    const h = harness([record()], () => {
      throw new Error(`boom ${metaEnv.META_CAPI_ACCESS_TOKEN}`);
    });
    const report = await runAdsConversionsTick({
      service: h.service,
      fetch: h.fetcher,
      config: configFromEnv(env(metaEnv)),
    });
    expect(h.rpcs[1].args).toMatchObject({ p_outcome: "RETRY", p_code: "meta_network_error" });
    expect(JSON.stringify(report)).not.toContain(metaEnv.META_CAPI_ACCESS_TOKEN);
  });
});

describe("contratos de desligado", () => {
  it("o agendador só chama o worker com EVA_ADS_CONVERSIONS_WORKER_ENABLED=true", () => {
    const scheduler = read("scripts/eva-scheduler.mjs");
    expect(scheduler).toContain('env.EVA_ADS_CONVERSIONS_WORKER_ENABLED === "true"');
    expect(scheduler).toContain('jobs.push("eva-ads-conversions-worker")');
  });

  it("a migration nasce com o flag desligado e só service_role opera a fila", () => {
    const sql = read("supabase/migrations/20261026320000_eva_ads_conversions.sql");
    expect(sql).toContain("values('eva.ads_conversions',false)");
    for (const fn of [
      "eva_ads_conversion_claim(text[],integer)",
      "eva_ads_conversion_finish(uuid,uuid,text,text)",
      "eva_ads_lead_attribution_record(uuid,uuid,jsonb,jsonb,text)",
    ]) {
      expect(sql).toContain(`grant execute on function public.${fn} to service_role;`);
      expect(sql).not.toMatch(
        new RegExp(
          `grant execute on function public\\.${fn.replace(/[()[\]]/g, "\\$&")} to authenticated`,
        ),
      );
    }
    // A fila não guarda telefone, e-mail nem nome.
    const jobs = sql.slice(sql.indexOf("create table private.eva_ads_conversion_jobs"));
    expect(jobs.slice(0, jobs.indexOf(");"))).not.toMatch(/phone|email|contact|name text/);
  });

  it("o worker Edge não loga valores", () => {
    const worker = read("supabase/functions/eva-ads-conversions-worker/index.ts");
    expect(worker).toContain("requireInternalOrServiceRoleRequest");
    expect(worker).not.toMatch(/console\.(log|error)\([^)]*(config|record|token)/i);
  });
});
