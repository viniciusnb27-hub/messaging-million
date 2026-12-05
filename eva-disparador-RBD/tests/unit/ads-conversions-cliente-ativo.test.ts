import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  configFromEnv,
  googleConversion,
  metaEvent,
  parseRecord,
} from "../../supabase/functions/_shared/ads-conversions";

const H = "a".repeat(64);
const record = (over: Record<string, unknown> = {}) =>
  parseRecord({
    jobId: "11111111-1111-4111-8111-111111111111",
    leaseId: "22222222-2222-4222-8222-222222222222",
    destination: "META",
    conversion: "ClienteAtivo",
    eventKey: "clienteativo:lead:abc",
    eventTime: "2026-10-29T12:00:00Z",
    currency: "BRL",
    user: { phSha256: H },
    click: { fbclid: "IwAR0abcdefgh", gclid: "Cj0KCQjw-abc_123" },
    utm: { source: "instagram", medium: "paid_social", campaign: "c1", content: "ad9" },
    ...over,
  })!;

describe("conversão Cliente ativo", () => {
  it("vai ao Meta como Subscribe, sem valor, com a origem/UTM do lead", () => {
    const event = metaEvent(record()) as Record<string, unknown>;
    expect(event.event_name).toBe("Subscribe");
    expect(event.event_id).toBe("clienteativo:lead:abc");
    expect(event.custom_data).toEqual({
      utm_source: "instagram",
      utm_medium: "paid_social",
      utm_campaign: "c1",
      utm_content: "ad9",
    });
  });

  it("Purchase continua com valor e agora também com UTM", () => {
    const event = metaEvent(record({ conversion: "Purchase", valueCents: 14990 })) as Record<
      string,
      unknown
    >;
    expect(event.event_name).toBe("Purchase");
    expect(event.custom_data).toMatchObject({
      value: 149.9,
      currency: "BRL",
      utm_source: "instagram",
    });
  });

  it("sem UTM não manda custom_data", () => {
    const event = metaEvent(record({ utm: undefined })) as Record<string, unknown>;
    expect(event.custom_data).toBeUndefined();
  });

  it("Google só envia com a ação ACTIVE configurada e clique", () => {
    const env: Record<string, string> = {
      GOOGLE_ADS_DEVELOPER_TOKEN: "synthetic-dev-token",
      GOOGLE_ADS_CLIENT_ID: "synthetic-client-id",
      GOOGLE_ADS_CLIENT_SECRET: "synthetic-client-secret",
      GOOGLE_ADS_REFRESH_TOKEN: "synthetic-refresh-token",
      GOOGLE_ADS_CUSTOMER_ID: "123-456-7890",
      GOOGLE_ADS_CONVERSION_ACTION_ACTIVE: "555666777",
    };
    const google = configFromEnv((name) => env[name]).google!;
    const out = googleConversion(record({ destination: "GOOGLE" }), google) as Record<
      string,
      unknown
    >;
    expect(out.conversionAction).toBe("customers/1234567890/conversionActions/555666777");
    expect(out.gclid).toBe("Cj0KCQjw-abc_123");
    expect(out.conversionValue).toBeUndefined();
    expect(googleConversion(record({ conversion: "Purchase" }), google)).toBeNull();
  });

  it("migration: só a virada para PAGANTE conta, sem mexer em flag", () => {
    const sql = readFileSync(
      "supabase/migrations/20261031237500_eva_ads_cliente_ativo.sql",
      "utf8",
    );
    expect(sql).toContain("('status.changed','ClienteAtivo'");
    expect(sql).toContain("p_conversion='ClienteAtivo'");
    expect(sql).toContain("<>'PAGANTE'");
    expect(sql).not.toContain("eva_feature_flag_defaults");
  });
});
