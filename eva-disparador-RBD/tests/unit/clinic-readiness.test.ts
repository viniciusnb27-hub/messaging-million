import { describe, expect, it, vi } from "vitest";
import {
  approvedClinicProviderBaseUrl,
  approvedClinicReturnUrl,
  evaluateClinicReadiness,
} from "../../supabase/functions/_shared/clinic-readiness";

describe("clinic readiness guards", () => {
  it("rejects missing, local, malformed and origin-mismatched returns", () => {
    expect(approvedClinicReturnUrl(undefined, "https://app.yattatecnologia.com", true)).toBeNull();
    expect(
      approvedClinicReturnUrl("https://localhost/return", "https://localhost", true),
    ).toBeNull();
    expect(
      approvedClinicReturnUrl(
        "https://app.yattatecnologia.com/return",
        "https://other.example",
        true,
      ),
    ).toBeNull();
    expect(
      approvedClinicReturnUrl(
        "https://app.yattatecnologia.com/return",
        "https://app.yattatecnologia.com",
        true,
      ),
    ).toContain("/return");
  });

  it("uses the provider adapter allowlist for the base URL", () => {
    expect(approvedClinicProviderBaseUrl(undefined)).toBe(false);
    expect(approvedClinicProviderBaseUrl("https://localhost")).toBe(false);
    expect(approvedClinicProviderBaseUrl("https://portal.mobimedical.com.br")).toBe(true);
    expect(approvedClinicProviderBaseUrl("https://portal.mobimedical.com.br/unapproved-path")).toBe(
      false,
    );
    expect(approvedClinicProviderBaseUrl("https://portal.mobimedical.com.br?secret=never")).toBe(
      false,
    );
  });

  it("fails closed on malformed or cross-unit config without reading credentials", async () => {
    const lookup = vi.fn(async () => ({ agentScopeValid: true, credentialConfigured: true }));
    const result = await evaluateClinicReadiness(
      {
        productId: "00000000-0000-4000-8000-000000000001",
        config: {
          empresa_id: "00000000-0000-4000-8000-000000000002",
          product_id: "00000000-0000-4000-8000-000000000001",
          provider_key: "MOBIMEDICAL",
          default_agent_id: "00000000-0000-4000-8000-000000000003",
        },
      },
      "00000000-0000-4000-8000-000000000004",
      lookup,
    );
    expect(result.configScopeValid).toBe(false);
    expect(result.agentScopeValid).toBe(false);
    expect(lookup).not.toHaveBeenCalled();
  });

  it("checks active same-company agent before credential and returns no secret", async () => {
    const lookup = vi.fn(async () => ({ agentScopeValid: true, credentialConfigured: true }));
    const result = await evaluateClinicReadiness(
      {
        productId: "00000000-0000-4000-8000-000000000001",
        config: {
          empresa_id: "00000000-0000-4000-8000-000000000004",
          product_id: "00000000-0000-4000-8000-000000000001",
          provider_key: "MOBIMEDICAL",
          default_agent_id: "00000000-0000-4000-8000-000000000003",
        },
      },
      "00000000-0000-4000-8000-000000000004",
      lookup,
    );
    expect(result.agentScopeValid).toBe(true);
    expect(result).not.toHaveProperty("api_token");
    expect(lookup).toHaveBeenCalledWith("00000000-0000-4000-8000-000000000003");
  });
});
