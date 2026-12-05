import { describe, expect, it } from "vitest";
import {
  cacheAgeSeconds,
  cacheState,
  cacheUsableForRequirement,
  CircuitBreaker,
  retryDelayMs,
} from "../../supabase/functions/_shared/public-data/cache";
import {
  normalize,
  cnpjDigits,
  normalizeCnpj,
  cepDigits,
  dddDigits,
} from "../../supabase/functions/_shared/public-data/normalize";
import { POLICIES, resolveConflict } from "../../supabase/functions/_shared/public-data/policies";
import {
  assertFixedEndpoint,
  MCP_TRUSTED_DATA_TOOLS,
  SOURCE_TRUST_REGISTRY,
} from "../../supabase/functions/_shared/public-data/provider";

describe("Trusted Data backend contract", () => {
  it("keeps YATTA_COFRE_CNPJ as the only CNPJ authority", () => {
    expect(POLICIES["company.cnpj.lookup"].primary).toBe("YATTA_COFRE_CNPJ");
    expect(SOURCE_TRUST_REGISTRY.company_cnpj.secondary).toEqual(["BRASILAPI"]);
    expect(SOURCE_TRUST_REGISTRY.company_cnpj.externalWinsSilently).toBe(false);
    expect(MCP_TRUSTED_DATA_TOOLS.lookup_company.primaryAuthority).toBe("YATTA_COFRE_CNPJ");
    expect(MCP_TRUSTED_DATA_TOOLS.lookup_company.providerSpecific).toBe(false);
  });

  it("resolves field conflicts by retaining the primary value", () => {
    const result = resolveConflict(
      { legal_name: "Yatta A", trade_name: "A" },
      { legal_name: "Yatta B", trade_name: "A" },
    );
    expect(result.state).toBe("FIELD_CONFLICT");
    expect(result.conflicts).toEqual([
      { field: "legal_name", primary: "Yatta A", secondary: "Yatta B", action: "KEEP_PRIMARY" },
    ]);
  });

  it("normalizes Cofre-shaped CNPJ data without exposing provider-specific output", () => {
    expect(
      normalize("company.cnpj.lookup", {
        basic: {
          cnpj: "11.222.333/0001-81",
          razaoSocial: "Yatta Tecnologia",
          nomeFantasia: "Yatta",
        },
        address: { uf: "SP" },
      }),
    ).toMatchObject({
      cnpj: "11222333000181",
      legal_name: "Yatta Tecnologia",
      trade_name: "Yatta",
      address: { uf: "SP" },
    });
  });

  it("rejects arbitrary BrasilAPI URLs and fixes every provider path", () => {
    expect(assertFixedEndpoint("postal.cep.lookup_v2", { cep: "01311000" })).toBe(
      "/api/cep/01311000",
    );
    expect(() =>
      assertFixedEndpoint("postal.cep.lookup_v2", { cep: "01311000", url: "https://evil.invalid" }),
    ).toThrow("arbitrary_url_forbidden");
  });

  it("covers normalization and resilience primitives", () => {
    expect(cnpjDigits("11.222.333/0001-81")).toBe("11222333000181");
    expect(normalizeCnpj("12.ABC.345/01DE-35")).toBe("12ABC34501DE35");
    expect(normalizeCnpj("12.abc.345/01de-35")).toBe("12ABC34501DE35");
    expect(normalizeCnpj("00.000.000/E08G-12")).toBe("00000000E08G12");
    expect(() => normalizeCnpj("12.ABC.345/01DE-34")).toThrow("invalid_cnpj");
    expect(() => normalizeCnpj("12.ABC.345/01DE-3A")).toThrow("invalid_cnpj");
    expect(() => normalizeCnpj("11.222.333/0001-80")).toThrow("invalid_cnpj");
    expect(cepDigits("01311-000")).toBe("01311000");
    expect(dddDigits("11")).toBe("11");
    const entry = { value: {}, storedAt: 1_000, freshUntil: 2_000 };
    expect(cacheState(entry, 1_500, true)).toBe("FRESH");
    expect(cacheState(entry, 3_000, true)).toBe("STALE_ALLOWED");
    expect(cacheAgeSeconds(entry, 4_001)).toBe(3);
    expect(retryDelayMs(0, 0)).toBe(250);
    const breaker = new CircuitBreaker(2, 100);
    breaker.failure(1);
    breaker.failure(2);
    expect(breaker.isOpen(50)).toBe(true);
    expect(breaker.isOpen(103)).toBe(false);
  });

  it("applies freshness requirements to cached results", () => {
    expect(cacheUsableForRequirement("STALE_ALLOWED", "fresh")).toBe(false);
    expect(cacheUsableForRequirement("STALE_ALLOWED", "allow_stale")).toBe(true);
    expect(cacheUsableForRequirement("STALE_ALLOWED", "live")).toBe(false);
    // Preserve the established default: omitted requirement allows stale cache.
    expect(cacheUsableForRequirement("STALE_ALLOWED", undefined)).toBe(true);
    expect(cacheUsableForRequirement("FRESH", "fresh")).toBe(true);
    expect(cacheUsableForRequirement("FRESH", "live")).toBe(true);
  });

  it("normalizes the alphanumeric CNPJ returned by the authoritative source", () => {
    expect(
      normalize("company.cnpj.lookup", {
        basic: {
          cnpj: "12.ABC.345/01DE-35",
          razaoSocial: "Empresa de teste",
        },
      }),
    ).toMatchObject({ cnpj: "12ABC34501DE35", legal_name: "Empresa de teste" });
  });
});
