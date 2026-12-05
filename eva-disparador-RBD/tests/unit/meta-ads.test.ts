import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it, vi } from "vitest";
import {
  buildRecommendations,
  nextBudget,
  parseMetaAdsReport,
  type MetaAdsReport,
} from "../../src/lib/eva/meta-ads";
import {
  applyControl,
  createFakeMetaAdsProvider,
  createMetaAdsProvider,
  createMetaClient,
  dateWindow,
  discoverAssets,
  fetchInsights,
  fetchObjects,
  metaErrorCode,
  MetaAdsError,
  normalizeAccountId,
  parseActions,
} from "../../supabase/functions/_shared/providers/meta-ads";

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
const env = (values: Record<string, string>) => (name: string) => values[name];

describe("Meta: leitura dos Insights", () => {
  it("conta leads e conversões sem dobrar Pixel + Conversions API", () => {
    expect(
      parseActions(
        [
          { action_type: "lead", value: "7" },
          { action_type: "offsite_conversion.fb_pixel_lead", value: "5" },
          { action_type: "offsite_conversion.fb_pixel_complete_registration", value: "3" },
          { action_type: "purchase", value: "2" },
          { action_type: "omni_purchase", value: "2" },
        ],
        [{ action_type: "purchase", value: "79.80" }],
      ),
    ).toEqual({ leads: 7, registrations: 3, trials: 0, purchases: 2, purchaseValueCents: 7980 });
  });

  it("lê por dia, em centavos, e recusa conta fora de BRL", async () => {
    const fetch = vi.fn(async (url: string) => {
      expect(url).toContain("/v23.0/act_123/insights");
      expect(url).toContain("level=campaign");
      return json({
        data: [
          {
            date_start: "2026-10-20",
            campaign_id: "9001",
            campaign_name: "Telemedicina",
            spend: "123.45",
            impressions: "1000",
            clicks: "20",
            inline_link_clicks: "15",
            actions: [{ action_type: "lead", value: "3" }],
            account_currency: "BRL",
          },
        ],
      });
    });
    const client = createMetaClient({ fetch, env: env({ META_ADS_ACCESS_TOKEN: "tok" }) });
    const rows = await fetchInsights(client, "act_123", "campaign", "2026-10-20", "2026-10-20");
    expect(rows[0]).toMatchObject({
      objectId: "9001",
      date: "2026-10-20",
      spendCents: 12345,
      impressions: 1000,
      clicks: 20,
      linkClicks: 15,
      leads: 3,
    });

    const usd = createMetaClient({
      fetch: async () =>
        json({ data: [{ date_start: "2026-10-20", campaign_id: "1", account_currency: "USD" }] }),
      env: env({ META_ADS_ACCESS_TOKEN: "tok" }),
    });
    await expect(
      fetchInsights(usd, "act_123", "campaign", "2026-10-20", "2026-10-20"),
    ).rejects.toMatchObject({
      code: "meta_currency_not_brl",
    });
  });

  it("orçamento vem em centavos e status/objetivo de cada nível", async () => {
    const fetch = vi.fn(async (url: string) => {
      if (url.includes("/campaigns"))
        return json({
          data: [
            {
              id: "1",
              name: "C",
              status: "ACTIVE",
              effective_status: "ACTIVE",
              daily_budget: "5000",
            },
          ],
        });
      if (url.includes("/adsets"))
        return json({ data: [{ id: "2", campaign_id: "1", name: "S" }] });
      return json({ data: [{ id: "3", campaign_id: "1", adset_id: "2", name: "A" }] });
    });
    const objects = await fetchObjects(
      createMetaClient({ fetch, env: env({ META_ADS_ACCESS_TOKEN: "tok" }) }),
      "act_1",
    );
    expect(
      objects.map((o) => [o.level, o.id, o.campaignId, o.adsetId, o.dailyBudgetCents]),
    ).toEqual([
      ["campaign", "1", "1", null, 5000],
      ["adset", "2", "1", "2", null],
      ["ad", "3", "1", "2", null],
    ]);
  });

  it("lista contas de anúncio, páginas e o Instagram ligado à página", async () => {
    const fetch = vi.fn(async (url: string) =>
      url.includes("/me/adaccounts")
        ? json({ data: [{ id: "act_9", name: "Conta", currency: "BRL", account_status: 1 }] })
        : json({
            data: [
              {
                id: "55",
                name: "Página",
                instagram_business_account: { id: "77", username: "mobi" },
              },
            ],
          }),
    );
    const assets = await discoverAssets(
      createMetaClient({ fetch, env: env({ META_ADS_ACCESS_TOKEN: "t" }) }),
    );
    expect(assets.map((a) => [a.kind, a.id, a.parentId])).toEqual([
      ["ad_account", "act_9", null],
      ["page", "55", null],
      ["instagram", "77", "55"],
    ]);
  });

  it("token só no cabeçalho; appsecret_proof quando há app secret; paginação só na Graph API", async () => {
    const calls: Array<{ url: string; auth: string | null }> = [];
    const fetch = vi.fn(async (url: string, init?: RequestInit) => {
      calls.push({ url, auth: new Headers(init?.headers).get("Authorization") });
      return calls.length === 1
        ? json({
            data: [{ id: "act_1" }],
            paging: { next: "https://graph.facebook.com/v23.0/next?after=x" },
          })
        : json({ data: [{ id: "act_2" }], paging: { next: "https://evil.example/steal" } });
    });
    const client = createMetaClient({
      fetch,
      env: env({ META_ADS_ACCESS_TOKEN: "secret-token", META_ADS_APP_SECRET: "app-secret" }),
    });
    const rows = await client.list("me/adaccounts");
    expect(rows).toHaveLength(2);
    expect(calls).toHaveLength(2);
    for (const call of calls) {
      expect(call.url).not.toContain("secret-token");
      expect(call.url).toMatch(/appsecret_proof=[0-9a-f]{64}/);
      expect(call.auth).toBe("Bearer secret-token");
    }
  });

  it("não corta a lista em silêncio: passou do limite de páginas, falha", async () => {
    const fetch = vi.fn(async () =>
      json({ data: [{ id: "x" }], paging: { next: "https://graph.facebook.com/v23.0/next" } }),
    );
    const client = createMetaClient({ fetch, env: env({ META_ADS_ACCESS_TOKEN: "t" }) });
    await expect(client.list("me/adaccounts")).rejects.toThrow("meta_pagination_limit");
  });

  it("aceita META_ADS_ACESS_TOKEN (nome criado errado) e o nome certo vence", async () => {
    const auth: Array<string | null> = [];
    const fetch = vi.fn(async (_url: string, init?: RequestInit) => {
      auth.push(new Headers(init?.headers).get("Authorization"));
      return json({ data: [] });
    });
    await createMetaClient({ fetch, env: env({ META_ADS_ACESS_TOKEN: "legado" }) }).list(
      "me/adaccounts",
    );
    await createMetaClient({
      fetch,
      env: env({ META_ADS_ACCESS_TOKEN: "certo", META_ADS_ACESS_TOKEN: "legado" }),
    }).list("me/adaccounts");
    expect(auth).toEqual(["Bearer legado", "Bearer certo"]);
  });

  it("sem o segredo do token não chama a Meta", () => {
    const fetch = vi.fn();
    expect(() => createMetaClient({ fetch, env: env({}) })).toThrow(MetaAdsError);
    expect(fetch).not.toHaveBeenCalled();
  });

  it("traduz erros da Graph API em códigos estáveis", () => {
    expect(metaErrorCode(400, { error: { code: 190 } })).toBe("meta_token_invalid");
    expect(metaErrorCode(403, { error: { code: 200 } })).toBe("meta_permission_missing");
    expect(metaErrorCode(400, { error: { code: 17 } })).toBe("meta_rate_limited");
    expect(metaErrorCode(500, null)).toBe("meta_http_500");
  });

  it("normaliza o id da conta e a janela em São Paulo", () => {
    expect(normalizeAccountId("123")).toBe("act_123");
    expect(() => normalizeAccountId("act_x")).toThrow(MetaAdsError);
    expect(dateWindow(new Date("2026-10-25T02:00:00Z"), 3)).toEqual({
      since: "2026-10-22",
      until: "2026-10-24",
    });
  });
});

describe("Meta: controles", () => {
  it("pausa e confirma lendo de volta", async () => {
    const fetch = vi.fn(async (_url: string, init?: RequestInit) =>
      init?.method === "POST" ? json({ success: true }) : json({ status: "PAUSED" }),
    );
    const back = await applyControl(
      createMetaClient({ fetch, env: env({ META_ADS_ACCESS_TOKEN: "t" }) }),
      "9001",
      {
        action: "pause",
      },
    );
    expect(back.status).toBe("PAUSED");
    const post = fetch.mock.calls.find(([, init]) => init?.method === "POST");
    expect(String(post?.[1]?.body)).toBe("status=PAUSED");
  });

  it("orçamento que a Meta não confirma vira falha", async () => {
    const fetch = vi.fn(async (_url: string, init?: RequestInit) =>
      init?.method === "POST"
        ? json({ success: true })
        : json({ status: "ACTIVE", daily_budget: "5000" }),
    );
    await expect(
      applyControl(createMetaClient({ fetch, env: env({ META_ADS_ACCESS_TOKEN: "t" }) }), "9001", {
        action: "set_daily_budget",
        cents: 6000,
      }),
    ).rejects.toMatchObject({ code: "meta_change_not_confirmed" });
  });
});

const report = (
  campaigns: Array<Record<string, unknown>>,
  extra: Record<string, unknown> = {},
): MetaAdsReport =>
  parseMetaAdsReport({
    access: { manager: true, diretoria: true, enabled: true },
    settings: { max_daily_budget_cents: 10000, max_increase_pct: 50 },
    roi_source: "eva_roas_report",
    campaigns: campaigns.map((c) => ({
      id: "1",
      name: "Telemedicina",
      status: "ACTIVE",
      effective_status: "ACTIVE",
      daily_budget_cents: 5000,
      spend_cents: 30000,
      leads: 20,
      sales: 0,
      revenue_cents: 0,
      ...c,
    })),
    ...extra,
  });

describe("recomendações em português", () => {
  it("venda barata com LTV alto: sugere aumentar dentro do limite", () => {
    const [r] = buildRecommendations(
      report([{ sales: 5, cac_cents: 6000, ltv_estimated_cents: 47880 }]),
    );
    expect(r.code).toBe("SCALE_UP");
    expect(r.text).toContain("traz venda a R$");
    expect(r.text).toContain("vale aumentar");
    expect(r.proposal).toEqual({ action: "set_daily_budget", cents: 6000 });
  });

  it("no teto: não propõe passar do limite", () => {
    const [r] = buildRecommendations(
      report([
        { sales: 5, cac_cents: 6000, ltv_estimated_cents: 47880, daily_budget_cents: 10000 },
      ]),
    );
    expect(r.code).toBe("SCALE_UP");
    expect(r.proposal).toBeNull();
    expect(r.text).toContain("limite");
  });

  it("muito gasto e nenhuma venda: sugere pausar", () => {
    const [r] = buildRecommendations(report([{ spend_cents: 40000 }]));
    expect(r).toMatchObject({ code: "PAUSE", proposal: { action: "pause" } });
  });

  it("cliente mais caro que o LTV: sugere reduzir 20%", () => {
    const [r] = buildRecommendations(
      report([{ sales: 1, cac_cents: 60000, ltv_estimated_cents: 47880 }]),
    );
    expect(r).toMatchObject({
      code: "REDUCE",
      proposal: { action: "set_daily_budget", cents: 4000 },
    });
  });

  it("pouco gasto não gera opinião; lead sem campanha pede para conferir as UTMs", () => {
    const out = buildRecommendations(
      report([{ spend_cents: 1000 }], { unmatched: { leads: 3, sales: 0, revenue_cents: 0 } }),
    );
    expect(out.map((r) => r.code)).toEqual(["FIX_TRACKING"]);
  });

  it("aumento respeita o teto e o percentual máximo", () => {
    expect(nextBudget(5000, "up", { maxDailyBudgetCents: 100000, maxIncreasePct: 10 })).toBe(5500);
    expect(nextBudget(5000, "up", { maxDailyBudgetCents: 5200, maxIncreasePct: 50 })).toBe(5200);
    expect(nextBudget(5000, "down", { maxDailyBudgetCents: 100000, maxIncreasePct: 50 })).toBe(
      4000,
    );
  });
});

describe("adaptador sobre a base de provedores", () => {
  const token = env({ META_ADS_ACCESS_TOKEN: "tok" });

  it("leitura retenta limite de taxa e registra a falha em português, sem o token", async () => {
    const lines: Array<{ message: string; code: string }> = [];
    let calls = 0;
    const provider = createMetaAdsProvider({
      env: token,
      retry: { maxAttempts: 2, baseDelayMs: 1, maxDelayMs: 1 },
      runtime: {
        fetch: async () =>
          ++calls === 1 ? json({ error: { code: 17 } }, 400) : json({ data: [] }),
        sleep: async () => undefined,
        logger: (line) => lines.push(line),
      },
    });
    await expect(provider.listAssets()).resolves.toEqual([]);
    expect(calls).toBe(3); // 1ª falha + nova tentativa (contas e páginas)
    expect(lines).toHaveLength(1);
    expect(lines[0]).toMatchObject({ code: "meta_rate_limited" });
    expect(lines[0].message).toContain("Falha ao chamar meta");
    expect(JSON.stringify(lines)).not.toContain("tok");
  });

  it("mudar status ou orçamento nunca é retentado", async () => {
    let posts = 0;
    const provider = createMetaAdsProvider({
      env: token,
      retry: { maxAttempts: 3, baseDelayMs: 1, maxDelayMs: 1 },
      runtime: {
        fetch: async () => {
          posts += 1;
          return json({ error: { code: 17 } }, 400);
        },
        sleep: async () => undefined,
        logger: () => undefined,
      },
    });
    await expect(provider.applyControl("9001", { action: "pause" })).rejects.toMatchObject({
      code: "meta_rate_limited",
    });
    expect(posts).toBe(1);
  });

  it("timeout vira código estável", async () => {
    const provider = createMetaAdsProvider({
      env: token,
      runtime: {
        fetch: async () => {
          throw Object.assign(new Error("t"), { name: "TimeoutError" });
        },
        logger: () => undefined,
      },
    });
    await expect(provider.listObjects("act_1")).rejects.toMatchObject({ code: "meta_timeout" });
  });

  it("a versão falsa guarda os controles sem rede", async () => {
    const fake = createFakeMetaAdsProvider();
    const back = await fake.applyControl("9001", { action: "set_daily_budget", cents: 6000 });
    expect(back.dailyBudgetCents).toBe(6000);
    expect(fake.controls).toEqual([
      { objectId: "9001", control: { action: "set_daily_budget", cents: 6000 } },
    ]);
  });
});

describe("ligação: desligada por padrão", () => {
  it("agendador, inventário e config conhecem a Edge, com gate OFF", async () => {
    const root = process.cwd();
    const scheduler = await readFile(resolve(root, "scripts/eva-scheduler.mjs"), "utf8");
    expect(scheduler).toContain('env.EVA_META_ADS_SYNC_ENABLED === "true"');
    const inventory = JSON.parse(
      await readFile(resolve(root, "supabase/functions/inventory.json"), "utf8"),
    );
    expect(inventory.functions["eva-meta-ads"].secret).toContain("META_ADS_ACCESS_TOKEN");
    const toml = await readFile(resolve(root, "supabase/config.toml"), "utf8");
    expect(toml).toMatch(/\[functions\.eva-meta-ads\]\r?\nverify_jwt = true/);
    const migration = await readFile(
      resolve(root, "supabase/migrations/20261026330000_eva_meta_ads.sql"),
      "utf8",
    );
    expect(migration).toContain("('eva.meta_ads', false");
  });
});
