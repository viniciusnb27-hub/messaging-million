import { describe, expect, it, vi } from "vitest";
import type { AdsIntegrationsStatus } from "@/lib/eva/ads-integrations";
import {
  BADGE_LABEL,
  canVerify,
  integrationBadge,
  integrationByKey,
  INTEGRATIONS,
  recordCheck,
  summarizeBadges,
  uniqueVerifiers,
  verifierId,
  verifyAll,
  type CheckOutcome,
} from "@/lib/eva/integrations/integration-catalog";

const item = (key: string) => integrationByKey(key)!;

describe("catálogo de integrações", () => {
  it("tem os 16 cartões pedidos, cada um com nome e uma linha de finalidade", () => {
    expect(INTEGRATIONS.map((i) => i.name)).toEqual([
      "Asaas",
      "WhatsApp (UAZAPI)",
      "WhatsApp oficial",
      "Salvy",
      "Automind",
      "MobiMedical / LSX",
      "BrasilNFe",
      "Resend",
      "ElevenLabs",
      "Meta Lead Ads",
      "Meta Pixel",
      "Meta Conversions API",
      "Google Ads",
      "Landing pages",
      "Site",
      "Base de Leads",
    ]);
    for (const i of INTEGRATIONS) {
      expect(i.purpose.length).toBeGreaterThan(10);
      expect(i.purpose).not.toContain("\n");
    }
  });

  it("não usa jargão nem nome de credencial nos textos", () => {
    const text = JSON.stringify(
      INTEGRATIONS.map(({ name, purpose, usage, limits }) => [name, purpose, usage, limits]),
    );
    expect(text).not.toMatch(/_TOKEN|_KEY|canário|runbook|postura|provider/i);
  });

  it("os selos usam só os quatro rótulos do dono", () => {
    expect(Object.values(BADGE_LABEL).sort()).toEqual(
      ["Com erro", "Desligado", "Funcionando", "Não verificado"].sort(),
    );
  });
});

describe("selo de cada cartão", () => {
  const none = { checks: {} };

  it("sem teste e sem leitura, fica Não verificado", () => {
    expect(integrationBadge(item("asaas"), none)).toBe("unverified");
    expect(integrationBadge(item("site"), none)).toBe("unverified");
  });

  it("o teste feito aqui manda no selo", () => {
    const check = (state: CheckOutcome["state"]) => ({
      checks: { asaas: { state } as CheckOutcome },
    });
    expect(integrationBadge(item("asaas"), check("verified"))).toBe("working");
    expect(integrationBadge(item("asaas"), check("error"))).toBe("error");
    expect(integrationBadge(item("asaas"), check("not_configured"))).toBe("off");
  });

  it("Pixel e API de Conversões dividem o mesmo teste", () => {
    expect(verifierId(item("meta-pixel").verifier)).toBe(verifierId(item("meta-capi").verifier));
    const ids = uniqueVerifiers().map((v) => v.id);
    expect(new Set(ids).size).toBe(ids.length);
    expect(ids).toEqual([
      "asaas",
      "connection:uazapi",
      "ads:whatsapp_cloud",
      "connection:salvy",
      "connection:lsx",
      "connection:resend",
      "ads:meta_ads",
      "ads:conversions",
      "ads:google_ads",
    ]);
  });

  it("ElevenLabs, Automind e Base de Leads leem o estado que já existe", () => {
    expect(
      integrationBadge(item("elevenlabs"), { checks: {}, voice: { state: "operational" } }),
    ).toBe("working");
    expect(integrationBadge(item("elevenlabs"), { checks: {}, voice: { state: "disabled" } })).toBe(
      "off",
    );
    expect(
      integrationBadge(item("automind"), {
        checks: {},
        automind: { enabled: false, hasError: false },
      }),
    ).toBe("off");
    expect(
      integrationBadge(item("automind"), {
        checks: {},
        automind: { enabled: true, hasError: true },
      }),
    ).toBe("error");
    expect(
      integrationBadge(item("base-de-leads"), {
        checks: {},
        leadBase: { catalogEnabled: false, enrichmentEnabled: false },
      }),
    ).toBe("off");
  });

  it("anúncios: sem chave é Desligado, chave testada é Funcionando", () => {
    const ads: AdsIntegrationsStatus = {
      diretoria: true,
      generatedAt: null,
      spendFlag: null,
      channels: [
        {
          channel: "google_ads",
          flags: [{ key: "eva.google_ads_sync", enabled: true, updatedAt: null }],
          credentials: [
            {
              secretName: "GOOGLE_ADS_DEVELOPER_TOKEN",
              required: true,
              kind: "secret",
              configured: true,
              configuredAt: null,
              last4: "1234",
            },
          ],
          lastSyncAt: null,
          lastError: null,
          lastCheck: {
            ok: true,
            state: "verified",
            reason: "authenticated",
            sources: {},
            checkedAt: null,
          },
        },
        {
          channel: "meta_ads",
          flags: [],
          credentials: [
            {
              secretName: "META_ADS_ACCESS_TOKEN",
              required: true,
              kind: "secret",
              configured: false,
              configuredAt: null,
              last4: null,
            },
          ],
          lastSyncAt: null,
          lastError: null,
          lastCheck: null,
        },
      ],
    };
    expect(integrationBadge(item("google-ads"), { checks: {}, ads })).toBe("working");
    expect(integrationBadge(item("meta-lead-ads"), { checks: {}, ads })).toBe("off");
  });
});

describe("Verificar tudo", () => {
  it("respeita 6 por hora e 3 por hora no Asaas", () => {
    let history = {};
    for (let i = 0; i < 3; i++) history = recordCheck(history, "asaas", 1000 + i);
    expect(canVerify(history, "asaas", 2000)).toBe(false);
    expect(canVerify(history, "asaas", 1000 + 61 * 60 * 1000)).toBe(true);
    for (let i = 0; i < 5; i++) history = recordCheck(history, "connection:salvy", 1000 + i);
    expect(canVerify(history, "connection:salvy", 2000)).toBe(true);
    history = recordCheck(history, "connection:salvy", 1500);
    expect(canVerify(history, "connection:salvy", 2000)).toBe(false);
  });

  it("testa cada serviço uma vez, pula o que estourou o limite e não para no erro", async () => {
    const run = vi.fn(async (verifier) => {
      if (verifier.kind === "connection" && verifier.provider === "lsx")
        throw new Error("rede caiu");
      return { state: "verified" } as CheckOutcome;
    });
    let history = {};
    for (let i = 0; i < 3; i++) history = recordCheck(history, "asaas", Date.now());
    const result = await verifyAll(run, history);
    expect(run).toHaveBeenCalledTimes(uniqueVerifiers().length - 1);
    expect(result.skippedByLimit).toEqual(["asaas"]);
    expect(result.couldNotRun).toEqual(["connection:lsx"]);
    expect(result.outcomes["connection:salvy"]?.state).toBe("verified");
    expect(result.outcomes["ads:conversions"]?.state).toBe("verified");
  });

  it("o limite do servidor também conta como pulado", async () => {
    const run = vi.fn(async () => {
      throw new Error("Limite de testes atingido (6 por hora).");
    });
    const result = await verifyAll(run, {});
    expect(result.skippedByLimit).toHaveLength(uniqueVerifiers().length);
    expect(result.couldNotRun).toEqual([]);
  });

  it("resume o resultado em uma frase", () => {
    expect(
      summarizeBadges(["working", "working", "error", "off", "unverified", "unverified"]),
    ).toBe("2 de 6 funcionando · 1 com erro · 1 desligado · 2 não verificados");
  });
});
