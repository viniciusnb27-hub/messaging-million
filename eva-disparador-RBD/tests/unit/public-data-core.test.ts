import { describe, expect, it } from "vitest";
import {
  CAPABILITY_POLICIES,
  SOURCE_TRUST_REGISTRY,
} from "../../src/lib/eva/public-data/capabilities";
import { businessCalendarContext } from "../../src/lib/eva/public-data/business-calendar";
import { geoContext } from "../../src/lib/eva/public-data/geo-context";
import { createEvidence, explainEvidence } from "../../src/lib/eva/public-data/provenance";

describe("trusted public data core", () => {
  it("keeps Yatta as the only CNPJ primary authority", () => {
    expect(CAPABILITY_POLICIES["company.cnpj.lookup"].primarySourceId).toBe("YATTA_COFRE_CNPJ");
    expect(SOURCE_TRUST_REGISTRY.company_cnpj.secondary).toEqual(["BRASILAPI"]);
    expect(SOURCE_TRUST_REGISTRY.company_cnpj.externalWinsSilently).toBe(false);
  });

  it("makes explainability evidence-backed and non-KYC", () => {
    const evidence = createEvidence({
      capability: "company.cnpj.lookup",
      subjectHash: "abc",
      sourceClass: "YATTA_INTERNAL_AUTHORITATIVE",
      sourceId: "YATTA_COFRE_CNPJ",
      authority: "YATTA_COFRE_CNPJ",
      freshUntil: new Date(Date.now() + 60_000).toISOString(),
      traceId: "trace-12345678",
      confidence: "AUTHORITATIVE_SOURCE_PROXY",
    });
    expect(explainEvidence(evidence, "Customer360 enrichment").what_eva_did_not_infer).toContain(
      "identity verification",
    );
  });

  it("does not treat weekends or public holidays as business days", () => {
    expect(businessCalendarContext("2026-08-22", []).is_business_day).toBe(false);
    expect(
      businessCalendarContext("2026-08-21", [
        { date: "2026-08-21", name: "Fixture", type: "national", source: "BRASILAPI" },
      ]).is_business_day,
    ).toBe(false);
  });

  it("normalizes geo inputs and marks precision limits", () => {
    expect(geoContext({ cep: "01310-100", ddd: "11" })).toMatchObject({
      cep: "01310100",
      ddd: "11",
      timezone_authority: "not_guaranteed",
    });
    expect(() => geoContext({ cep: "123" })).toThrow("invalid_cep");
  });
});
