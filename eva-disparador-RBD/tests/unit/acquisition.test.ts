import { describe, expect, it } from "vitest";
import {
  ACQUISITION_CONNECTIONS,
  acquisitionConnectionStatus,
  acquisitionConnectionsSummary,
  acquisitionLeadOriginLabel,
  acquisitionLeadOwnerFromCrm,
  acquisitionPeriodDates,
  acquisitionPeriodStart,
  acquisitionRatios,
  buildLeadFormSnippet,
  buildUtmUrl,
  buildWhatsAppUtmLink,
  campaignCostPerSale,
  formatAcquisitionMoney,
  isValidWhatsAppNumber,
  parseAcquisitionLeadOwner,
  slugifyUtm,
} from "@/lib/eva/v11/acquisition";

describe("aquisição: métricas", () => {
  it("calcula CPL, CAC e ROAS só com dado real", () => {
    expect(
      acquisitionRatios({
        leads: 10,
        conversations: 4,
        trials: 2,
        sales: 2,
        spend: 100,
        revenue: 300,
      }),
    ).toEqual({ cpl: 10, cac: 50, roas: 3 });
  });

  it("sem gasto não inventa CPL, CAC nem ROAS", () => {
    const ratios = acquisitionRatios({
      leads: 10,
      conversations: 4,
      trials: null,
      sales: 2,
      spend: null,
      revenue: 300,
    });
    expect(ratios).toEqual({ cpl: null, cac: null, roas: null });
    expect(formatAcquisitionMoney(ratios.cpl)).toBe("—");
  });

  it("zero vendas não vira divisão por zero", () => {
    expect(campaignCostPerSale({ spend: 50, sales: 0 })).toBeNull();
  });
});

describe("aquisição: período em São Paulo", () => {
  it("hoje começa à meia-noite de São Paulo", () => {
    // 25/10/2026 01:00 UTC = 24/10 22:00 em São Paulo.
    expect(acquisitionPeriodStart("today", new Date("2026-10-25T01:00:00Z"))).toBe(
      "2026-10-24T03:00:00.000Z",
    );
  });

  it("semana começa na segunda", () => {
    // Domingo 25/10/2026 15:00 em São Paulo → segunda 19/10.
    expect(acquisitionPeriodStart("week", new Date("2026-10-25T18:00:00Z"))).toBe(
      "2026-10-19T03:00:00.000Z",
    );
  });
});

describe("aquisição: links e formulário", () => {
  const utm = { source: "Instagram", medium: "Bio", campaign: "MEI Curitiba Out" };

  it("normaliza a UTM", () => {
    expect(slugifyUtm("MEI Curitiba — Outubro!")).toBe("mei_curitiba_outubro");
  });

  it("gera link wa.me com 55 e código da campanha", () => {
    const link = buildWhatsAppUtmLink({ phone: "(41) 99726-4160", message: "Oi!", utm });
    expect(link.startsWith("https://wa.me/5541997264160?text=")).toBe(true);
    expect(decodeURIComponent(link.split("text=")[1] ?? "")).toBe(
      "Oi! [instagram|bio|mei_curitiba_out]",
    );
  });

  it("valida o número", () => {
    expect(isValidWhatsAppNumber("41 99726-4160")).toBe(true);
    expect(isValidWhatsAppNumber("9972")).toBe(false);
  });

  it("acrescenta UTM numa URL", () => {
    expect(buildUtmUrl("https://mobimedical.com.br/?a=1", utm)).toBe(
      "https://mobimedical.com.br/?a=1&utm_source=instagram&utm_medium=bio&utm_campaign=mei_curitiba_out",
    );
  });

  it("formulário escapa o endereço e leva a UTM oculta", () => {
    const snippet = buildLeadFormSnippet({ endpoint: 'https://x.test/l?a="b"', utm });
    expect(snippet).toContain('action="https://x.test/l?a=&quot;b&quot;"');
    expect(snippet).toContain(
      '<input type="hidden" name="utm_campaign" value="mei_curitiba_out" />',
    );
  });
});

describe("aquisição: conexões e leads", () => {
  it("sem contrato, toda conexão fica aguardando e sem segredo", () => {
    for (const connection of ACQUISITION_CONNECTIONS) {
      const status = acquisitionConnectionStatus(connection.key, null);
      expect(status.state).toBe("unknown");
      expect(status.secretsConfigured).toBeNull();
    }
    expect(acquisitionConnectionsSummary(null)).toEqual({
      total: ACQUISITION_CONNECTIONS.length,
      connected: 0,
      errors: 0,
      known: false,
    });
  });

  it("lê o dono no formato do contrato", () => {
    expect(parseAcquisitionLeadOwner("EVA_INTERNO")).toBe("eva");
    expect(parseAcquisitionLeadOwner("VENDEDOR:abc")).toBe("seller");
    expect(parseAcquisitionLeadOwner("REVENDA:1")).toBe("reseller");
    expect(parseAcquisitionLeadOwner("FRANQUIA:2")).toBe("franchise");
    expect(parseAcquisitionLeadOwner(null)).toBe("unassigned");
  });

  it("sem vendedor no CRM não vira Eva", () => {
    expect(acquisitionLeadOwnerFromCrm({ assigned_seller_id: null })).toBe("unassigned");
    expect(acquisitionLeadOwnerFromCrm({ assigned_seller_id: "u1" })).toBe("seller");
  });

  it("rotula a origem", () => {
    expect(acquisitionLeadOriginLabel({ channel: "ANUNCIO_META" })).toBe("Meta Ads");
    expect(acquisitionLeadOriginLabel({ routingSource: "campaign_qualified_reply" })).toBe(
      "Resposta a disparo WhatsApp",
    );
    expect(acquisitionLeadOriginLabel({})).toBe("Não informada");
  });
});

describe("aquisição: mesma fonte do ROAS", () => {
  it("CAC inclui o custo de IA, igual ao eva_roas_report", () => {
    const ratios = acquisitionRatios({
      leads: 10,
      conversations: 4,
      trials: null,
      sales: 2,
      spend: 100,
      revenue: 300,
      aiCost: 20,
    });
    expect(ratios.cac).toBe(60);
    expect(ratios.roas).toBe(3);
  });

  it("sem gasto e sem custo de IA o CAC fica vazio", () => {
    expect(
      acquisitionRatios({
        leads: 1,
        conversations: 1,
        trials: null,
        sales: 1,
        spend: null,
        revenue: 50,
        aiCost: 0,
      }).cac,
    ).toBeNull();
  });

  it("datas do período usam o dia de São Paulo", () => {
    // 25/10/2026 01:00 UTC = 24/10 22:00 em São Paulo (sábado); a semana começa na segunda 19/10.
    const now = new Date("2026-10-25T01:00:00Z");
    expect(acquisitionPeriodDates("today", now)).toEqual({
      start: "2026-10-24",
      end: "2026-10-24",
    });
    expect(acquisitionPeriodDates("week", now)).toEqual({ start: "2026-10-19", end: "2026-10-24" });
  });
});
