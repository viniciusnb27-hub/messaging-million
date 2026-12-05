import { beforeEach, describe, expect, it, vi } from "vitest";

const rpc = vi.fn();

vi.mock("../src/lib/env", () => ({
  env: {
    appName: "EVA Flow",
    useMocks: false,
    apiUrl: "http://localhost:8787",
    supabaseUrl: "https://projeto.supabase.co",
    supabaseAnonKey: "local-anon-key",
  },
}));

vi.mock("../src/lib/supabase", () => ({ supabase: { rpc } }));

const {
  fetchSaasBillingOverview,
  formatCompetence,
  formatDate,
  formatPriceCents,
  mapSaasBillingOverview,
} = await import("../src/lib/saas-billing");

describe("saas-billing helpers", () => {
  it("never invents a price: empty price reads as 'A definir'", () => {
    expect(formatPriceCents(null)).toBe("A definir");
    expect(formatPriceCents(undefined)).toBe("A definir");
    expect(formatPriceCents(123456).replace(/\s/g, " ")).toBe("R$ 1.234,56");
  });

  it("formats competence and dates in pt-BR", () => {
    expect(formatCompetence("2026-10")).toBe("10/2026");
    expect(formatCompetence(null)).toBe("-");
    expect(formatDate("2026-11-10")).toBe("10/11/2026");
    expect(formatDate("")).toBe("-");
  });

  it("maps partial data with defensive defaults", () => {
    const overview = mapSaasBillingOverview({ tenants: [{ tenantId: "t1", name: "A" }] });
    expect(overview.scope).toBe("TENANT");
    expect(overview.billingEnabled).toBe(false);
    expect(overview.plans).toEqual([]);
    expect(overview.tenants[0]?.usage).toEqual([]);
    expect(overview.tenants[0]?.invoices).toEqual([]);
    expect(mapSaasBillingOverview(null).tenants).toEqual([]);
  });
});

describe("saas-billing against Supabase", () => {
  beforeEach(() => vi.clearAllMocks());

  it("reads the overview RPC", async () => {
    rpc.mockResolvedValueOnce({
      data: { scope: "PLATFORM", billingEnabled: false, jobEnabled: false, plans: [], tenants: [] },
      error: null,
    });
    const overview = await fetchSaasBillingOverview();
    expect(rpc).toHaveBeenCalledWith("saas_billing_overview", { input: {} });
    expect(overview.scope).toBe("PLATFORM");
    expect(overview.jobEnabled).toBe(false);
  });

  it("hides backend details on error", async () => {
    rpc.mockResolvedValueOnce({
      data: null,
      error: { code: "42501", message: "permission denied for gestor" },
    });
    await expect(fetchSaasBillingOverview()).rejects.toThrow(
      "Não foi possível carregar a cobrança SaaS.",
    );
  });
});
