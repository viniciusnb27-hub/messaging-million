import { describe, expect, it, vi } from "vitest";
import { mockLeadDataClient, LEAD_VAULT_PRESETS } from "@/lib/eva/lead-vault/mock-client";
import { resolveLeadDataClient } from "@/lib/eva/lead-vault/client-factory";
import { createSameOriginLeadDataTransport } from "@/lib/eva/lead-vault/same-origin-transport";
import { interpretLeadVaultQueryDeterministically } from "@/lib/eva/lead-vault/query-intent";
describe("Lead Vault isolated contracts", () => {
  it("keeps demo and effects off", async () => {
    const x = await mockLeadDataClient.getOverview();
    expect(x.dataMode).toBe("DEMO");
    expect(LEAD_VAULT_PRESETS).toHaveLength(5);
    expect(
      (
        await mockLeadDataClient.previewSegment({
          source: "ALL",
          activeOnly: true,
          mei: "ALL",
          ifood: "ALL",
          market: "ALL",
          cnae: "",
          phone: "ALL",
          uf: "ALL",
          city: "",
          contactState: "ALL",
          fit: "ALL",
        })
      ).estimated,
    ).toBe(true);
  });
  it("keeps NODE_PRIMARY in DEMO until the explicit browser read-only flag is enabled", () => {
    vi.stubEnv("VITE_LEAD_VAULT_DATA_MODE", "NODE_PRIMARY");
    vi.stubEnv("VITE_LEAD_VAULT_READ_ONLY_ENABLED", "false");
    const r = resolveLeadDataClient({ tenantId: "t", empresaId: "e", ownerCLevel: false });
    expect(r.mode).toBe("DEMO");
    expect(r.reason).toBe("read_only_browser_flag_disabled");
    vi.unstubAllEnvs();
  });
  it("falls back to DEMO when the same-origin gateway is unavailable", async () => {
    vi.stubEnv("VITE_LEAD_VAULT_DATA_MODE", "NODE_PRIMARY");
    vi.stubEnv("VITE_LEAD_VAULT_READ_ONLY_ENABLED", "true");
    const fetchImpl = vi.fn(
      async () => new Response(JSON.stringify({ error: "lead_data_unavailable" }), { status: 503 }),
    );
    const r = resolveLeadDataClient({
      tenantId: "tenant",
      empresaId: "11111111-1111-4111-8111-111111111111",
      ownerCLevel: true,
      transport: createSameOriginLeadDataTransport({ accessToken: "session-token", fetchImpl }),
    });
    expect((await r.client.getOverview()).dataMode).toBe("DEMO");
    expect(fetchImpl).toHaveBeenCalledWith(
      "/api/lead-data/v1/query",
      expect.objectContaining({ method: "POST", credentials: "same-origin" }),
    );
    vi.unstubAllEnvs();
  });
  it("interprets only allowlisted deterministic filters", () => {
    const p = interpretLeadVaultQueryDeterministically("restaurantes iFood com whatsapp válido");
    expect(p.externalEffects).toBe(false);
    expect(p.filters).toMatchObject({
      ifood: "YES",
      phone: "VALID_MOBILE",
      market: "FOOD_SERVICE",
    });
  });
});
