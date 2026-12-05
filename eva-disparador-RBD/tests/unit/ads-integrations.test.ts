import { describe, expect, it } from "vitest";
import {
  adsMessage,
  connectionState,
  credentialText,
  parseAdsIntegrationsStatus,
  spendByChannel,
  validateCredentialInput,
  validateReason,
  type AdsChannelStatus,
} from "@/lib/eva/ads-integrations";
import { parseRoasReport } from "@/lib/eva/roas";

const raw = {
  diretoria: true,
  generatedAt: "2026-10-26T15:00:00Z",
  spendFlag: { key: "eva.ads_spend_import", enabled: false, updatedAt: null },
  channels: [
    {
      channel: "meta_ads",
      flags: [{ key: "eva.meta_ads", enabled: true, updatedAt: "2026-10-26T10:00:00Z" }],
      credentials: [
        {
          secretName: "META_ADS_ACCESS_TOKEN",
          required: true,
          kind: "secret",
          configured: true,
          configuredAt: "2026-10-25T12:00:00Z",
          last4: "a1b2",
        },
        { secretName: "META_ADS_APP_SECRET", required: false, kind: "secret", configured: false },
      ],
      lastSyncAt: "2026-10-26T09:00:00Z",
      lastError: { code: "meta_token_invalid", at: "2026-10-26T08:00:00Z" },
      lastCheck: {
        ok: true,
        state: "verified",
        reason: "authenticated",
        sources: { META_ADS_ACCESS_TOKEN: "vault", X: "bogus" },
        checked_at: "2026-10-26T11:00:00Z",
      },
    },
    { channel: "desconhecido" },
    { channel: "google_ads" },
  ],
};

describe("Integrações → Anúncios (regras da tela)", () => {
  it("lê o status com cuidado: canal desconhecido sai, faltas viram listas vazias", () => {
    const status = parseAdsIntegrationsStatus(raw);
    expect(status.diretoria).toBe(true);
    expect(status.channels.map((c) => c.channel)).toEqual(["meta_ads", "google_ads"]);
    expect(status.channels[0].lastCheck?.sources).toEqual({ META_ADS_ACCESS_TOKEN: "vault" });
    expect(status.channels[0].lastCheck?.checkedAt).toBe("2026-10-26T11:00:00Z");
    expect(status.channels[1]).toMatchObject({ flags: [], credentials: [], lastError: null });
    expect(parseAdsIntegrationsStatus(null)).toEqual({
      diretoria: false,
      generatedAt: null,
      channels: [],
      spendFlag: null,
    });
  });

  it("conectado, incompleto, não conectado e erro", () => {
    const [meta] = parseAdsIntegrationsStatus(raw).channels;
    expect(connectionState(meta)).toBe("connected");
    const empty: AdsChannelStatus = {
      ...meta,
      credentials: meta.credentials.map((c) => ({ ...c, configured: false })),
      lastCheck: null,
    };
    expect(connectionState(empty)).toBe("not_connected");
    const viaEnv: AdsChannelStatus = {
      ...empty,
      lastCheck: {
        ok: true,
        state: "verified",
        reason: "authenticated",
        sources: { META_ADS_ACCESS_TOKEN: "env" },
        checkedAt: null,
      },
    };
    expect(connectionState(viaEnv)).toBe("connected");
    const partial: AdsChannelStatus = {
      ...empty,
      credentials: [{ ...empty.credentials[0] }, { ...empty.credentials[1], configured: true }],
    };
    expect(connectionState(partial)).toBe("partial");
    const failed: AdsChannelStatus = {
      ...meta,
      lastCheck: {
        ok: false,
        state: "error",
        reason: "meta_ads_credential_rejected",
        sources: {},
        checkedAt: null,
      },
    };
    expect(connectionState(failed)).toBe("error");
  });

  it("mostra só a data e o final da credencial, nunca o valor", () => {
    const [meta] = parseAdsIntegrationsStatus(raw).channels;
    expect(credentialText(meta.credentials[0])).toBe("Salva em 25/10/2026 · final a1b2");
    expect(credentialText(meta.credentials[1])).toBe("Opcional, não configurada");
    expect(credentialText({ ...meta.credentials[0], configured: false }, "env")).toBe(
      "Nas variáveis do servidor",
    );
  });

  it("traduz os códigos para português e nunca mostra o código cru", () => {
    expect(adsMessage("authenticated")).toMatch(/Conexão confirmada/);
    expect(adsMessage("whatsapp_cloud_number_missing")).toMatch(/Dispositivos/);
    expect(adsMessage("meta_http_418")).not.toContain("meta_http");
    expect(adsMessage("x_rate_limited")).toMatch(/pausa/);
    expect(adsMessage(null)).toBe("Não foi possível concluir.");
  });

  it("valida o que a Diretoria cola antes de mandar", () => {
    expect(
      validateCredentialInput({ secretName: "GOOGLE_ADS_CUSTOMER_ID", kind: "id" }, "123-456-7890"),
    ).toBeNull();
    expect(
      validateCredentialInput({ secretName: "GOOGLE_ADS_CUSTOMER_ID", kind: "id" }, "12345"),
    ).toMatch(/10 dígitos/);
    expect(
      validateCredentialInput({ secretName: "META_ADS_AD_ACCOUNT_ID", kind: "id" }, "act_998877"),
    ).toBeNull();
    expect(
      validateCredentialInput(
        { secretName: "META_ADS_ACCESS_TOKEN", kind: "secret" },
        "abc def ghi",
      ),
    ).toMatch(/espaços/);
    expect(
      validateCredentialInput({ secretName: "META_ADS_ACCESS_TOKEN", kind: "secret" }, ""),
    ).toBe("Cole o valor.");
    expect(validateReason("ok")).not.toBeNull();
    expect(validateReason("Ligando para a campanha de novembro")).toBeNull();
  });

  it("o gasto vem do relatório do ROI, por canal", () => {
    const report = parseRoasReport({
      period: { start: "2026-10-20", end: "2026-10-26" },
      rows: [
        { channel: "ANUNCIO_META", campaign_key: "1", spend_cents: 1500 },
        { channel: "ANUNCIO_META", campaign_key: "2", spend_cents: 500 },
        { channel: "ANUNCIO_GOOGLE", campaign_key: "3", spend_cents: 700 },
      ],
    });
    expect(spendByChannel(report, "ANUNCIO_META")).toBe(2000);
    expect(spendByChannel(report, "ANUNCIO_GOOGLE")).toBe(700);
    expect(spendByChannel(null, "ANUNCIO_META")).toBe(0);
  });
});
