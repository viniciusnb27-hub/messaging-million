import { afterEach, describe, expect, it, vi } from "vitest";
import {
  ADS_CREDENTIAL_NAMES,
  adsEnv,
  clearAdsCredentialCache,
  fetchSavedCredentials,
} from "../../supabase/functions/_shared/ads-credentials.ts";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";

const baseEnv: Record<string, string> = {
  SUPABASE_URL: "https://fixture.supabase.co/",
  SUPABASE_SERVICE_ROLE_KEY: "service-fixture",
  META_ADS_ACCESS_TOKEN: "env-meta-token",
};
const env = (name: string) => baseEnv[name];
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

afterEach(() => clearAdsCredentialCache());

describe("credenciais de anúncios (Vault com fallback para env)", () => {
  it("lê os valores salvos da empresa pela RPC de service_role e prefere o salvo à env", async () => {
    const fetch = vi.fn(async () =>
      json({ META_ADS_ACCESS_TOKEN: "vault-meta-token", OUTRO_SEGREDO: "ignorado" }),
    );
    const result = await adsEnv({
      empresaId: "empresa-1",
      names: ADS_CREDENTIAL_NAMES.meta_ads,
      env,
      fetch,
    });
    expect(result.env("META_ADS_ACCESS_TOKEN")).toBe("vault-meta-token");
    expect(result.env("OUTRO_SEGREDO")).toBeUndefined();
    expect(result.sources).toEqual({
      META_ADS_ACCESS_TOKEN: "vault",
      META_ADS_AD_ACCOUNT_ID: "missing",
      META_ADS_APP_SECRET: "missing",
    });
    const [url, init] = fetch.mock.calls[0] as unknown as [string, RequestInit];
    expect(url).toBe("https://fixture.supabase.co/rest/v1/rpc/eva_ads_credentials_runtime");
    expect(JSON.parse(String(init.body))).toEqual({
      p_empresa_id: "empresa-1",
      p_names: ["META_ADS_ACCESS_TOKEN", "META_ADS_AD_ACCOUNT_ID", "META_ADS_APP_SECRET"],
    });
  });

  it("sem valor salvo usa a env var de sempre e marca a origem como env", async () => {
    const result = await adsEnv({
      empresaId: "empresa-1",
      names: ["META_ADS_ACCESS_TOKEN"],
      env,
      fetch: async () => json({}),
    });
    expect(result.env("META_ADS_ACCESS_TOKEN")).toBe("env-meta-token");
    expect(result.sources.META_ADS_ACCESS_TOKEN).toBe("env");
  });

  it("RPC fora do ar, resposta inválida ou rede caída nunca quebram: vale a env", async () => {
    for (const fetch of [
      async () => json({ message: "boom" }, 500),
      async () => new Response("não é json", { status: 200 }),
      async () => {
        throw new Error("rede");
      },
    ]) {
      clearAdsCredentialCache();
      const result = await adsEnv({
        empresaId: null,
        names: ["META_ADS_ACCESS_TOKEN"],
        env,
        fetch,
      });
      expect(result.env("META_ADS_ACCESS_TOKEN")).toBe("env-meta-token");
    }
  });

  it("sem URL ou chave de serviço (testes, script local) nem tenta o banco", async () => {
    const fetch = vi.fn();
    const values = await fetchSavedCredentials({
      empresaId: "empresa-1",
      names: ["META_ADS_ACCESS_TOKEN"],
      env: () => undefined,
      fetch,
    });
    expect(values).toEqual({});
    expect(fetch).not.toHaveBeenCalled();
  });

  it("pede só nomes do catálogo e guarda em cache por 60 segundos", async () => {
    const fetch = vi.fn(async () => json({ WHATSAPP_CLOUD_ACCESS_TOKEN: "vault-wa" }));
    let now = 1_000;
    const read = () =>
      fetchSavedCredentials({
        empresaId: null,
        names: ["WHATSAPP_CLOUD_ACCESS_TOKEN", "SUPABASE_SERVICE_ROLE_KEY"],
        env,
        fetch,
        now: () => now,
      });
    expect(await read()).toEqual({ WHATSAPP_CLOUD_ACCESS_TOKEN: "vault-wa" });
    const [, init] = fetch.mock.calls[0] as unknown as [string, RequestInit];
    expect(JSON.parse(String(init.body)).p_names).toEqual(["WHATSAPP_CLOUD_ACCESS_TOKEN"]);
    now += 30_000;
    await read();
    expect(fetch).toHaveBeenCalledTimes(1);
    now += 31_000;
    await read();
    expect(fetch).toHaveBeenCalledTimes(2);
  });

  it("o catálogo das Edges é o mesmo da migration", () => {
    const migration = readFileSync(
      resolve(process.cwd(), "supabase/migrations/20261026900000_eva_ads_integracoes_tela.sql"),
      "utf8",
    );
    for (const [channel, names] of Object.entries(ADS_CREDENTIAL_NAMES)) {
      for (const name of names) expect(migration).toContain(`('${channel}', '${name}'`);
    }
    const inSql = [
      ...migration.matchAll(
        /\('(?:meta_ads|google_ads|conversions|whatsapp_cloud)', '([A-Z_]+)', (?:true|false)/g,
      ),
    ].map((m) => m[1]);
    expect(inSql.sort()).toEqual(Object.values(ADS_CREDENTIAL_NAMES).flat().sort());
  });

  it("os adaptadores leem pelo leitor com Vault", () => {
    const read = (path: string) => readFileSync(resolve(process.cwd(), path), "utf8");
    expect(read("supabase/functions/eva-meta-ads/index.ts")).toContain("adsEnv({ empresaId");
    expect(read("supabase/functions/eva-google-ads-sync/index.ts")).toContain("adsEnv({ empresaId");
    expect(read("supabase/functions/eva-ads-conversions-worker/index.ts")).toContain(
      "adsEnv({ empresaId: null",
    );
    expect(read("supabase/functions/whatsapp-cloud-templates/index.ts")).toContain("adsEnv(");
    expect(read("supabase/functions/whatsapp-cloud-webhook/index.ts")).toContain("adsEnv(");
    expect(read("supabase/functions/_shared/whatsappProvider.ts")).toContain("adsEnv(");
  });
});
