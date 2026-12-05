import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  adsAttributionCall,
  leadConversionEventId,
} from "../../supabase/functions/_shared/crm-inbound-lead-ads.ts";

const source = readFileSync("supabase/functions/crm-inbound-lead/index.ts", "utf8");
const conversionsSql = readFileSync(
  "supabase/migrations/20261026320000_eva_ads_conversions.sql",
  "utf8",
);

const FBP = "fb.1.1730000000000.1234567890";
const FBC = "fb.1.1730000000000.IwAR0abcdefgh";

describe("crm-inbound-lead: aceite de anúncios e sinais do site", () => {
  it("sem consent nada é gravado (payload antigo continua igual)", () => {
    expect(adsAttributionCall(undefined, { utm_source: "meta" })).toBeNull();
    expect(adsAttributionCall({ fbclid: "IwAR0abcdefgh", fbp: FBP }, {})).toBeNull();
  });

  it("consent concedido grava cliques, cookies do Pixel e UTMs do metadata", () => {
    expect(
      adsAttributionCall(
        {
          fbclid: " IwAR0abcdefgh ",
          fbc: FBC,
          fbp: FBP,
          gclid: "Cj0KCQjw-abc_123",
          gbraid: "0AAAAAabcdef",
          wbraid: "CjkKCQjwabcdef",
          landing_url: "https://mobimedical.com.br/pre-cadastro",
          consent: { granted: true, version: "site-ads-2026-10" },
        },
        { utm_source: "meta", utm_campaign: "x".repeat(300), utm_medium: "", nota: "ignorada" },
      ),
    ).toEqual({
      signals: {
        fbclid: "IwAR0abcdefgh",
        gclid: "Cj0KCQjw-abc_123",
        gbraid: "0AAAAAabcdef",
        wbraid: "CjkKCQjwabcdef",
        fbc: FBC,
        fbp: FBP,
        utm_source: "meta",
        utm_campaign: "x".repeat(200),
      },
      consent: { granted: true, version: "site-ads-2026-10" },
    });
  });

  it("fbclid/gclid do metadata entram quando ads não traz o próprio", () => {
    expect(
      adsAttributionCall(
        { consent: { granted: true, version: "v1" } },
        { fbclid: "IwAR0metadata1", gclid: "Cj0metadata1" },
      )?.signals,
    ).toEqual({ fbclid: "IwAR0metadata1", gclid: "Cj0metadata1" });
  });

  it("id fora do formato da tabela é descartado e não derruba o lead", () => {
    expect(
      adsAttributionCall(
        {
          fbclid: "curto",
          gclid: "tem espaço inválido",
          fbc: "fb.1.123.x",
          fbp: "fb.1.1730000000000.abc",
          consent: { granted: true, version: "v1" },
        },
        { fbclid: "a/b?c=d-invalid" },
      )?.signals,
    ).toEqual({});
  });

  it("consent recusado revoga e não grava sinal nenhum", () => {
    expect(
      adsAttributionCall(
        { fbclid: "IwAR0abcdefgh", fbp: FBP, consent: { granted: false, version: "v1" } },
        { utm_source: "meta" },
      ),
    ).toEqual({ signals: {}, consent: { granted: false } });
  });

  it("event_id do Lead é o mesmo da fila da Conversions API", () => {
    expect(leadConversionEventId("EC400000-0000-4000-8000-000000000012")).toBe(
      "lead:lead:ec400000-0000-4000-8000-000000000012",
    );
    // Fila: lower(conversion)||':'||lower(dedupeRef), com dedupeRef = 'lead:'||lead_id.
    expect(conversionsSql).toContain("v_ref:='lead:'||v_lead::text;");
    expect(conversionsSql).toContain("lower(m.conversion)||':'||lower(r->>'dedupeRef')");
  });
});

describe("crm-inbound-lead: integração com a fila de conversões", () => {
  it("valida ads com objeto estrito e versão do aceite no formato da tabela", () => {
    expect(source).toMatch(/ads: z\s*\.object\(/);
    expect(source).toContain("version: z.string().trim().regex(ADS_CONSENT_VERSION)");
    expect(source.match(/\.strict\(\)/g)?.length).toBeGreaterThanOrEqual(2);
    expect(source).toContain("landing_url: z.string().trim().url().max(1000).optional()");
  });

  it("grava o aceite pela RPC da captação, com fonte própria", () => {
    expect(source).toContain('db.rpc("eva_ads_lead_attribution_record"');
    expect(source).toContain('p_source: "SITE_API"');
  });

  it("lead novo grava o marco lead.created sem dado pessoal", () => {
    const at = source.indexOf('event_type: "lead.created"');
    expect(at).toBeGreaterThan(0);
    const block = source.slice(source.lastIndexOf("if (wasCreated) {", at), at + 400);
    expect(block).toContain('aggregate_type: "client"');
    expect(block).not.toMatch(/phone|email|name/);
  });

  it("a resposta continua com lead_id e created e traz o event_id do Pixel", () => {
    expect(source).toContain("lead_id: resolvedLeadId,");
    expect(source).toContain("created: wasCreated,");
    expect(source).toContain("lead_event_id: leadConversionEventId(resolvedLeadId)");
  });
});
