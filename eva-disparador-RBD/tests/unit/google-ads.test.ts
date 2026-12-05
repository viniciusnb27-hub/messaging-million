import { readFileSync } from "node:fs";
import { describe, expect, it, vi } from "vitest";
import {
  campaignQuery,
  createFakeGoogleAdsProvider,
  createGoogleAdsProvider,
  dateRange,
  fetchAccessToken,
  loadCredentials,
  parseCampaignRows,
  parseClickRows,
  toSpendIngestRows,
  type FetchLike,
  type GoogleAdsCredentials,
} from "../../supabase/functions/_shared/providers/google-ads";
import {
  googleAdsErrorMessage,
  parseGoogleAdsReport,
  recommendCampaigns,
  type GoogleAdsRow,
} from "../../src/lib/eva/google-ads-client";

const credentials: GoogleAdsCredentials = {
  developerToken: "dev-token",
  clientId: "client-id",
  clientSecret: "client-secret",
  refreshToken: "refresh-token",
  loginCustomerId: "1112223334",
  apiVersion: "v23",
};

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

const silent = { logger: () => undefined, sleep: async () => undefined };

/** fetch falso: OAuth devolve token; o resto vai para `api`. */
function fakeFetch(api: (url: string, body: any) => Response | Promise<Response>) {
  const calls: Array<{ url: string; body: any; headers: Record<string, string> }> = [];
  const fetchImpl: FetchLike = async (url, init) => {
    if (url.startsWith("https://oauth2.googleapis.com/")) return json({ access_token: "tok" });
    const body = JSON.parse(String(init.body));
    calls.push({ url, body, headers: init.headers as Record<string, string> });
    return api(url, body);
  };
  return { fetchImpl, calls };
}

describe("Google Ads: credenciais e OAuth", () => {
  it("exige os quatro segredos e aceita os opcionais", () => {
    expect(() => loadCredentials(() => undefined)).toThrowError("google_ads_secrets_missing");
    const env: Record<string, string> = {
      GOOGLE_ADS_DEVELOPER_TOKEN: "a",
      GOOGLE_ADS_CLIENT_ID: "b",
      GOOGLE_ADS_CLIENT_SECRET: "c",
      GOOGLE_ADS_REFRESH_TOKEN: "d",
      GOOGLE_ADS_LOGIN_CUSTOMER_ID: "111-222-3334",
    };
    const loaded = loadCredentials((name) => env[name]);
    expect(loaded.loginCustomerId).toBe("1112223334");
    expect(loaded.apiVersion).toMatch(/^v\d+$/);
    expect(() =>
      loadCredentials((n) => (n === "GOOGLE_ADS_API_VERSION" ? "x1" : env[n])),
    ).toThrowError("google_ads_api_version_invalid");
  });

  it("troca o refresh token por access token e classifica o erro", async () => {
    const ok: FetchLike = vi.fn(async () => json({ access_token: "tok" }));
    await expect(fetchAccessToken(credentials, { fetch: ok, ...silent })).resolves.toBe("tok");
    expect(String((vi.mocked(ok).mock.calls[0][1] as RequestInit).body)).toContain(
      "grant_type=refresh_token",
    );
    const revoked: FetchLike = async () => json({ error: "invalid_grant" }, 400);
    await expect(
      fetchAccessToken(credentials, { fetch: revoked, ...silent }),
    ).rejects.toMatchObject({ code: "google_ads_refresh_token_invalid" });
  });

  it("retenta falha de rede na leitura e registra o log em português sem segredo", async () => {
    let attempts = 0;
    const logs: Array<{ message: string; code: string }> = [];
    const flaky: FetchLike = async () => {
      attempts += 1;
      if (attempts < 3) throw new Error("rede");
      return json({ access_token: "tok" });
    };
    await expect(
      fetchAccessToken(credentials, {
        fetch: flaky,
        sleep: async () => undefined,
        logger: (line) => logs.push(line),
      }),
    ).resolves.toBe("tok");
    expect(attempts).toBe(3);
    expect(logs[0].message).toContain("tentar de novo");
    expect(JSON.stringify(logs)).not.toContain("refresh-token");
  });
});

describe("Google Ads: leitura", () => {
  it("monta o GAQL do período e converte a resposta em linhas por dia", () => {
    const { start, end } = dateRange(3, new Date("2026-10-25T12:00:00Z"));
    expect([start, end]).toEqual(["2026-10-23", "2026-10-25"]);
    expect(campaignQuery(start, end)).toContain("BETWEEN '2026-10-23' AND '2026-10-25'");
    const rows = parseCampaignRows([
      {
        results: [
          {
            campaign: { id: "123", name: "Telemedicina", status: "ENABLED" },
            campaignBudget: { amountMicros: "20000000" },
            segments: { date: "2026-10-25" },
            metrics: {
              costMicros: "12500000",
              impressions: "900",
              clicks: "40",
              conversions: 3.5,
              conversionsValue: 0,
            },
          },
          { campaign: { id: "x" }, segments: { date: "2026-10-25" } },
        ],
      },
    ]);
    expect(rows).toEqual([
      expect.objectContaining({
        campaign_id: "123",
        budget_micros: 20000000,
        cost_micros: 12500000,
        clicks: 40,
        conversions: 3.5,
      }),
    ]);
    expect(toSpendIngestRows(rows)).toEqual([
      { date: "2026-10-25", campaignKey: "123", campaignName: "Telemedicina", amountCents: 1250 },
    ]);
  });

  it("corta o dia em São Paulo: às 22h de Brasília o dia ainda é o de Brasília", () => {
    // 2026-10-26T01:00Z = 25/10 22:00 em São Paulo (em UTC já seria dia 26).
    expect(dateRange(3, new Date("2026-10-26T01:00:00Z"))).toEqual({
      start: "2026-10-23",
      end: "2026-10-25",
    });
  });

  it("arredonda o gasto ao centavo, como a Meta", () => {
    const rows = parseCampaignRows({
      results: [
        {
          campaign: { id: "1" },
          segments: { date: "2026-10-25" },
          metrics: { costMicros: "12345678" },
        },
      ],
    });
    expect(toSpendIngestRows(rows)[0].amountCents).toBe(1235);
  });

  it("recusa conta que não está em reais", () => {
    const usd = {
      results: [
        {
          customer: { currencyCode: "USD" },
          campaign: { id: "1" },
          segments: { date: "2026-10-25" },
          metrics: { costMicros: "1000000" },
        },
      ],
    };
    expect(() => parseCampaignRows(usd)).toThrowError("google_ads_currency_not_brl");
    expect(
      parseCampaignRows({
        results: [{ ...usd.results[0], customer: { currencyCode: "BRL" } }],
      }),
    ).toHaveLength(1);
  });

  it("segue o nextPageToken até a última página", async () => {
    const row = (id: string) => ({
      campaign: { id },
      segments: { date: "2026-10-25" },
      metrics: { costMicros: "1000000" },
    });
    const { fetchImpl, calls } = fakeFetch((_url, body) =>
      body.pageToken
        ? json({ results: [row("2")] })
        : json({ results: [row("1")], nextPageToken: "p2" }),
    );
    const provider = createGoogleAdsProvider(credentials, { fetch: fetchImpl, ...silent });
    const rows = await provider.readCampaigns("1234567890", 3, new Date("2026-10-25T12:00:00Z"));
    expect(rows.map((r) => r.campaign_id)).toEqual(["1", "2"]);
    expect(calls).toHaveLength(2);
    expect(calls[1].body.pageToken).toBe("p2");
  });

  it("lê o gclid dos cliques, no máximo 3 dias, e ignora linhas incompletas", async () => {
    expect(
      parseClickRows({
        results: [
          {
            clickView: { gclid: "short" },
            campaign: { id: "1" },
            segments: { date: "2026-10-25" },
          },
        ],
      }),
    ).toEqual([]);
    const { fetchImpl, calls } = fakeFetch(() =>
      json({
        results: [
          {
            clickView: { gclid: "Cj0KCQiA-abcdef" },
            campaign: { id: "7" },
            segments: { date: "2026-10-25" },
          },
        ],
      }),
    );
    const provider = createGoogleAdsProvider(credentials, { fetch: fetchImpl, ...silent });
    const clicks = await provider.readClicks("1234567890", 30, new Date("2026-10-25T12:00:00Z"));
    expect(calls).toHaveLength(3);
    expect(clicks[0]).toEqual({
      gclid: "Cj0KCQiA-abcdef",
      campaign_id: "7",
      click_date: "2026-10-25",
    });
  });
});

describe("Google Ads: controles", () => {
  it("pausar e ativar mudam campaign.status", async () => {
    const { fetchImpl, calls } = fakeFetch(() => json({}));
    const provider = createGoogleAdsProvider(credentials, { fetch: fetchImpl, ...silent });
    await provider.applyChange("1234567890", { campaign_id: "55", action: "pause" });
    await provider.applyChange("1234567890", { campaign_id: "55", action: "enable" });
    expect(calls[0].url).toBe(
      "https://googleads.googleapis.com/v23/customers/1234567890/campaigns:mutate",
    );
    expect(calls[0].body.operations[0]).toEqual({
      updateMask: "status",
      update: { resourceName: "customers/1234567890/campaigns/55", status: "PAUSED" },
    });
    expect(calls[1].body.operations[0].update.status).toBe("ENABLED");
    expect(calls[0].headers["developer-token"]).toBe("dev-token");
    expect(calls[0].headers["login-customer-id"]).toBe("1112223334");
  });

  it("orçamento acha o recurso de orçamento da campanha e muda amount_micros", async () => {
    const { fetchImpl, calls } = fakeFetch((url) =>
      url.endsWith("googleAds:search")
        ? json({
            results: [{ campaign: { campaignBudget: "customers/1234567890/campaignBudgets/9" } }],
          })
        : json({}),
    );
    const provider = createGoogleAdsProvider(credentials, { fetch: fetchImpl, ...silent });
    await provider.applyChange("1234567890", {
      campaign_id: "55",
      action: "set_budget",
      to_budget_micros: 25000000,
    });
    expect(calls[1].url).toContain("campaignBudgets:mutate");
    expect(calls[1].body.operations[0]).toEqual({
      updateMask: "amount_micros",
      update: { resourceName: "customers/1234567890/campaignBudgets/9", amountMicros: "25000000" },
    });
  });

  it("mudança nunca retenta (uma única chamada mesmo com erro 500)", async () => {
    const { fetchImpl, calls } = fakeFetch(() => json({}, 500));
    const provider = createGoogleAdsProvider(credentials, { fetch: fetchImpl, ...silent });
    await expect(
      provider.applyChange("1234567890", { campaign_id: "55", action: "pause" }),
    ).rejects.toMatchObject({ code: "google_ads_api_error" });
    expect(calls).toHaveLength(1);
  });

  it("recusa campanha inválida, orçamento zero e traduz erro da API sem vazar detalhe", async () => {
    const { fetchImpl } = fakeFetch(() => json({ error: { message: "segredo" } }, 403));
    const provider = createGoogleAdsProvider(credentials, { fetch: fetchImpl, ...silent });
    await expect(
      provider.applyChange("1234567890", { campaign_id: "5; DROP", action: "pause" }),
    ).rejects.toMatchObject({ code: "google_ads_campaign_invalid" });
    await expect(
      provider.applyChange("1234567890", {
        campaign_id: "5",
        action: "set_budget",
        to_budget_micros: 0,
      }),
    ).rejects.toMatchObject({ code: "google_ads_budget_invalid" });
    await expect(
      provider.applyChange("1234567890", { campaign_id: "5", action: "pause" }),
    ).rejects.toMatchObject({ code: "google_ads_forbidden" });
  });

  it("a implementação falsa não usa rede e guarda a mudança", async () => {
    const fake = createFakeGoogleAdsProvider();
    await fake.applyChange("1234567890", { campaign_id: "5", action: "pause" });
    expect(fake.applied).toEqual([{ campaign_id: "5", action: "pause" }]);
    await expect(fake.readCampaigns("1234567890", 3)).resolves.toEqual([]);
  });
});

const row = (over: Partial<GoogleAdsRow>): GoogleAdsRow => ({
  campaignId: "1",
  name: "Camp",
  status: "ENABLED",
  dailyBudgetCents: 10000,
  spendCents: 100000,
  clicks: 100,
  impressions: 1000,
  conversions: 10,
  cpcCents: 1000,
  costPerConversionCents: 10000,
  ...over,
});

describe("Google Ads: sugestões em português (só métricas do Google)", () => {
  it("cobre os casos simples", () => {
    const [cheap, expensive, noConv, noClick, small, avg] = recommendCampaigns([
      row({ campaignId: "a", costPerConversionCents: 3000 }),
      row({ campaignId: "b", costPerConversionCents: 30000 }),
      row({ campaignId: "c", conversions: 0, costPerConversionCents: null }),
      row({
        campaignId: "d",
        clicks: 0,
        conversions: 0,
        costPerConversionCents: null,
        cpcCents: null,
      }),
      row({ campaignId: "e", spendCents: 1000 }),
      row({ campaignId: "f", costPerConversionCents: 14000 }),
    ]);
    expect(cheap).toMatchObject({ tone: "success" });
    expect(cheap.text).toContain("ROI");
    expect(expensive).toMatchObject({ tone: "danger" });
    expect(noConv.text).toContain("nenhuma conversão");
    expect(noClick.text).toContain("nenhum clique");
    expect(small.tone).toBe("neutral");
    expect(avg.text).toContain("dentro do esperado");
  });

  it("não sugere nada para campanha pausada nem fala de ROAS", () => {
    expect(recommendCampaigns([row({ status: "PAUSED" })])).toEqual([]);
    expect(JSON.stringify(recommendCampaigns([row({})]))).not.toMatch(/ROAS|CAC/);
  });
});

describe("Google Ads: cliente", () => {
  it("lê as métricas do banco e traduz erros do banco", () => {
    const report = parseGoogleAdsReport({
      rows: [
        {
          campaign_id: "9",
          campaign_name: "X",
          spend_cents: 5000,
          clicks: 20,
          conversions: 2,
          cpc_cents: 250,
          cost_per_conversion_cents: 2500,
        },
      ],
      totals: { spend_cents: 5000, clicks: 20, conversions: 2 },
    });
    expect(report.rows[0]).toMatchObject({
      campaignId: "9",
      cpcCents: 250,
      costPerConversionCents: 2500,
    });
    expect(report.totals.spendCents).toBe(5000);
    expect(googleAdsErrorMessage({ message: "google_ads_budget_change_too_large" })).toContain(
      "limite",
    );
    expect(googleAdsErrorMessage({ message: "boom" })).toContain("Tente de novo");
  });
});

describe("Google Ads: migration e Edge", () => {
  const sql = readFileSync("supabase/migrations/20261026340000_eva_google_ads.sql", "utf8");

  it("nasce com flags OFF, RLS e RPCs de escrita sem anon", () => {
    expect(sql).toMatch(/'eva\.google_ads_sync', false/);
    expect(sql).toMatch(/'eva\.google_ads_controls', false/);
    for (const table of [
      "eva_google_ads_campaign_daily",
      "eva_google_ads_clicks",
      "eva_google_ads_change_requests",
    ]) {
      expect(sql).toContain(`alter table public.${table} enable row level security`);
    }
    expect(sql).toContain(
      "revoke all on function public.eva_google_ads_ingest(uuid, text, jsonb, jsonb) from public, anon, authenticated",
    );
    expect(sql).toContain(
      "grant execute on function public.eva_google_ads_change_claim(uuid) to service_role",
    );
    expect(sql).not.toMatch(/grant (insert|update|delete)[^;]*to authenticated/);
  });

  it("o Google Ads não calcula ROI: nada de CPL, CAC, ROAS ou finanças no banco", () => {
    const body = sql
      .split("\n")
      .filter((line) => !line.trim().startsWith("--"))
      .join("\n");
    expect(body).not.toMatch(/\b(roas|cac_cents|cpl_cents|eva_finance_)/i);
  });

  it("a Edge usa o adaptador e entrega o gasto ao ROI pela RPC dele", () => {
    const edge = readFileSync("supabase/functions/eva-google-ads-sync/index.ts", "utf8");
    expect(edge).toContain("../_shared/providers/google-ads.ts");
    expect(edge).toContain('"eva_ads_spend_ingest"');
    expect(edge).toContain('p_source: "google_api"');
  });
});
