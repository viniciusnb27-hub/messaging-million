import { describe, expect, it, vi } from "vitest";
import { runAdsConnectionCheck } from "../../supabase/functions/_shared/ads-connection-check.ts";

type Call = { url: string; init: RequestInit };
function fakeFetch(responder: (url: string) => Response) {
  const calls: Call[] = [];
  const fetch = vi.fn(async (url: string, init: RequestInit) => {
    calls.push({ url, init });
    return responder(url);
  });
  return { fetch, calls };
}
const ok = () => new Response(JSON.stringify({ data: [] }), { status: 200 });
const envOf = (values: Record<string, string>) => (name: string) => values[name];
const now = () => new Date("2026-10-26T12:00:00Z");

const GOOGLE = {
  GOOGLE_ADS_DEVELOPER_TOKEN: "dev-token-fixture",
  GOOGLE_ADS_CLIENT_ID: "client-id-fixture",
  GOOGLE_ADS_CLIENT_SECRET: "client-secret-fixture",
  GOOGLE_ADS_REFRESH_TOKEN: "refresh-token-fixture",
};
const googleResponder = (url: string) =>
  url.startsWith("https://oauth2.googleapis.com/token")
    ? new Response(JSON.stringify({ access_token: "short-lived" }), { status: 200 })
    : ok();

describe("Testar conexão dos anúncios", () => {
  it("Meta Ads: sem token diz o que falta e não chama a Meta", async () => {
    const { fetch } = fakeFetch(ok);
    const result = await runAdsConnectionCheck("meta_ads", { env: envOf({}), fetch, now });
    expect(result).toMatchObject({
      ok: false,
      state: "not_configured",
      reason: "meta_ads_not_configured",
    });
    expect(fetch).not.toHaveBeenCalled();
  });

  it("Meta Ads: um GET em /me/adaccounts com prova do app quando há chave secreta", async () => {
    const { fetch, calls } = fakeFetch(ok);
    const result = await runAdsConnectionCheck("meta_ads", {
      env: envOf({ META_ADS_ACCESS_TOKEN: "meta-token", META_ADS_APP_SECRET: "app-secret" }),
      fetch,
      now,
    });
    expect(result).toEqual({
      ok: true,
      provider: "meta_ads",
      state: "verified",
      status: 200,
      reason: "authenticated",
      checkedAt: "2026-10-26T12:00:00.000Z",
      externalEffects: false,
    });
    const url = new URL(calls[0].url);
    expect(url.pathname).toBe("/v23.0/me/adaccounts");
    expect(url.searchParams.get("appsecret_proof")).toMatch(/^[0-9a-f]{64}$/);
    expect(calls[0].init.method).toBe("GET");
    expect((calls[0].init.headers as Record<string, string>).Authorization).toBe(
      "Bearer meta-token",
    );
    expect(JSON.stringify(result)).not.toContain("meta-token");
  });

  it("Meta Ads: token recusado, limite e queda viram códigos fixos", async () => {
    const env = envOf({ META_ADS_ACCESS_TOKEN: "meta-token" });
    const cases: Array<[() => Response, string]> = [
      [() => new Response("{}", { status: 400 }), "meta_ads_credential_rejected"],
      [() => new Response("{}", { status: 401 }), "meta_ads_credential_rejected"],
      [() => new Response("{}", { status: 429 }), "meta_ads_rate_limited"],
      [() => new Response("{}", { status: 503 }), "meta_ads_unavailable"],
    ];
    for (const [responder, reason] of cases) {
      const { fetch } = fakeFetch(responder);
      expect((await runAdsConnectionCheck("meta_ads", { env, fetch })).reason).toBe(reason);
    }
    const down = vi.fn(async () => {
      throw new Error("rede");
    });
    expect((await runAdsConnectionCheck("meta_ads", { env, fetch: down })).reason).toBe(
      "meta_ads_unreachable",
    );
  });

  it("Google Ads: troca o refresh token e lista as contas acessíveis com o token de desenvolvedor", async () => {
    const { fetch, calls } = fakeFetch(googleResponder);
    const result = await runAdsConnectionCheck("google_ads", { env: envOf(GOOGLE), fetch });
    expect(result.state).toBe("verified");
    expect(calls.map((c) => c.url)).toEqual([
      "https://oauth2.googleapis.com/token",
      "https://googleads.googleapis.com/v23/customers:listAccessibleCustomers",
    ]);
    expect((calls[1].init.headers as Record<string, string>)["developer-token"]).toBe(
      "dev-token-fixture",
    );
  });

  it("Google Ads: faltando credencial não chama ninguém; OAuth recusado vira credencial recusada", async () => {
    const none = fakeFetch(ok);
    expect(
      (await runAdsConnectionCheck("google_ads", { env: envOf({}), fetch: none.fetch })).reason,
    ).toBe("google_ads_not_configured");
    expect(none.fetch).not.toHaveBeenCalled();
    const refused = fakeFetch(
      () => new Response(JSON.stringify({ error: "invalid_grant" }), { status: 400 }),
    );
    expect(
      (await runAdsConnectionCheck("google_ads", { env: envOf(GOOGLE), fetch: refused.fetch }))
        .reason,
    ).toBe("google_ads_credential_rejected");
  });

  it("Conversões: lê o pixel da Meta e, com ação do Google, confere o OAuth; sem destino diz o que falta", async () => {
    const empty = fakeFetch(ok);
    expect(
      (await runAdsConnectionCheck("conversions", { env: envOf({}), fetch: empty.fetch })).reason,
    ).toBe("conversions_not_configured");

    const both = fakeFetch(googleResponder);
    const result = await runAdsConnectionCheck("conversions", {
      env: envOf({
        META_CAPI_PIXEL_ID: "123456789",
        META_CAPI_ACCESS_TOKEN: "capi-token",
        GOOGLE_ADS_CONVERSION_ACTION_PURCHASE: "987654",
        ...GOOGLE,
      }),
      fetch: both.fetch,
    });
    expect(result.state).toBe("verified");
    expect(both.calls[0].url).toBe("https://graph.facebook.com/v21.0/123456789?fields=id");
    expect(both.calls.every((c) => !c.url.includes("/events"))).toBe(true);

    const badPixel = fakeFetch(() => new Response("{}", { status: 404 }));
    expect(
      (
        await runAdsConnectionCheck("conversions", {
          env: envOf({ META_CAPI_PIXEL_ID: "123456789", META_CAPI_ACCESS_TOKEN: "capi-token" }),
          fetch: badPixel.fetch,
        })
      ).reason,
    ).toBe("conversions_meta_not_found");
  });

  it("WhatsApp oficial: precisa do token e do número; lê só o id do número", async () => {
    const env = envOf({ WHATSAPP_CLOUD_ACCESS_TOKEN: "wa-token" });
    const missing = fakeFetch(ok);
    expect(
      (await runAdsConnectionCheck("whatsapp_cloud", { env, fetch: missing.fetch })).reason,
    ).toBe("whatsapp_cloud_number_missing");
    expect(missing.fetch).not.toHaveBeenCalled();

    const { fetch, calls } = fakeFetch(ok);
    const result = await runAdsConnectionCheck("whatsapp_cloud", {
      env,
      fetch,
      whatsappPhoneNumberId: "1098765432",
    });
    expect(result.state).toBe("verified");
    expect(calls[0].url).toBe("https://graph.facebook.com/v23.0/1098765432?fields=id");
  });
});
