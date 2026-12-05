import { describe, expect, it } from "vitest";
import {
  collectGithub,
  competenceMonths,
  InfraBillingError,
  parseContaboInstances,
  parseContaboToken,
  parseGithubUsage,
  parsePtax,
  parseSupabaseAddons,
  parseSupabaseOrgPlan,
  parseSupabaseProjects,
  priceContaboInstances,
  sanitizeContaboPrices,
} from "../../supabase/functions/_shared/infra-billing";
import { infraErrorText, parseInfraBillingStatus } from "../../src/lib/eva/infra-billing";

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

describe("GitHub: uso do mês", () => {
  it("soma o netAmount em USD, em centavos", () => {
    expect(
      parseGithubUsage({
        usageItems: [
          { sku: "actions_linux", grossAmount: 1.2, discountAmount: 1.2, netAmount: 0 },
          { sku: "copilot", grossAmount: 19, discountAmount: 0, netAmount: 19 },
          { sku: "storage", netAmount: 0.335 },
        ],
      }),
    ).toEqual({ usdCents: 1934, items: 3 });
  });
  it("recusa corpo sem usageItems", () => {
    expect(() => parseGithubUsage({ message: "x" })).toThrow(InfraBillingError);
  });
  it("soma as duas organizações e traduz 403 em código fixo", async () => {
    const ok = await collectGithub({
      fetcher: async (url) =>
        json({ usageItems: [{ netAmount: url.includes("yattatecnologia/") ? 10 : 5 }] }),
      token: "t",
      orgs: ["yattatecnologia", "YattaTecnologiaTI"],
      month: "2026-10-01",
    });
    expect(ok).toMatchObject({
      supplier_key: "infra_github",
      currency: "USD",
      original_cents: 1500,
    });
    await expect(
      collectGithub({
        fetcher: async () => json({}, 403),
        token: "t",
        orgs: ["x"],
        month: "2026-10-01",
      }),
    ).rejects.toMatchObject({ code: "github_org_403" });
  });
});

describe("Supabase: plano e addons", () => {
  it("lê o plano da organização", () => {
    expect(parseSupabaseOrgPlan({ id: "o", plan: "PRO" })).toBe("pro");
    expect(() => parseSupabaseOrgPlan({})).toThrow(InfraBillingError);
  });
  it("lista só projetos ativos da organização", () => {
    expect(
      parseSupabaseProjects(
        [
          { ref: "a", organization_slug: "org1", status: "ACTIVE_HEALTHY" },
          { ref: "b", organization_slug: "org2", status: "ACTIVE_HEALTHY" },
          { ref: "c", organization_slug: "org1", status: "INACTIVE" },
        ],
        "org1",
      ),
    ).toEqual(["a"]);
  });
  it("soma addons mensais e converte o preço por hora", () => {
    const parsed = parseSupabaseAddons({
      selected_addons: [
        { type: "compute_instance", variant: { price: { amount: 10, interval: "monthly" } } },
        { type: "pitr", variant: { price: { amount: 0.1, interval: "hourly" } } },
      ],
    });
    expect(parsed).toEqual({ usdCents: 8300, addons: ["compute_instance", "pitr"] });
    expect(parseSupabaseAddons({ selected_addons: [] }).usdCents).toBe(0);
    expect(() => parseSupabaseAddons({})).toThrow(InfraBillingError);
  });
});

describe("Contabo: instâncias e preço", () => {
  it("lê token e paginação", () => {
    expect(parseContaboToken({ access_token: "abc" })).toBe("abc");
    expect(() => parseContaboToken({})).toThrow(InfraBillingError);
    expect(
      parseContaboInstances({
        data: [{ instanceId: 1, productId: "V45", status: "running" }],
        _pagination: { totalPages: 2 },
      }),
    ).toEqual({ instances: [{ id: "1", productId: "V45", status: "running" }], totalPages: 2 });
  });
  it("soma pelo preço cadastrado, ignora cancelada e acusa produto sem preço", () => {
    const prices = sanitizeContaboPrices({
      V45: { amount: 12.5, currency: "EUR" },
      V1: { amount: -3, currency: "EUR" },
      V9: { amount: 5, currency: "GBP" },
    });
    expect(Object.keys(prices)).toEqual(["V45"]);
    expect(
      priceContaboInstances(
        [
          { productId: "V45", status: "running" },
          { productId: "V45", status: "running" },
          { productId: "V45", status: "cancelled" },
          { productId: "V99", status: "running" },
        ],
        prices,
      ),
    ).toEqual({ currency: "EUR", cents: 2500, counted: 2, unpriced: ["V99"] });
  });
  it("recusa moedas misturadas", () => {
    expect(() =>
      priceContaboInstances(
        [
          { productId: "A", status: "running" },
          { productId: "B", status: "running" },
        ],
        { A: { amount: 1, currency: "EUR" }, B: { amount: 1, currency: "USD" } },
      ),
    ).toThrow(InfraBillingError);
  });
});

describe("PTAX e competência", () => {
  it("usa a última cotação de venda do dia e devolve null sem boletim", () => {
    expect(parsePtax({ value: [{ cotacaoVenda: 5.1 }, { cotacaoVenda: 5.2345 }] })).toBeCloseTo(
      5.2345,
    );
    expect(parsePtax({ value: [] })).toBeNull();
  });
  it("calcula o mês atual e o anterior na data de São Paulo", () => {
    expect(competenceMonths(new Date("2026-11-07T15:00:00Z"))).toEqual({
      current: "2026-11-01",
      previous: "2026-10-01",
    });
    expect(competenceMonths(new Date("2027-01-01T01:00:00Z"))).toEqual({
      current: "2026-12-01",
      previous: "2026-11-01",
    });
  });
});

describe("Painel: leitura do status", () => {
  it("ignora fornecedor desconhecido e traduz o código de falha", () => {
    const status = parseInfraBillingStatus({
      enabled: true,
      suppliers: [
        { supplierKey: "infra_github", dueDay: 5, lastError: "secret_missing", latest: null },
        { supplierKey: "outro" },
      ],
    });
    expect(status.suppliers).toHaveLength(1);
    expect(status.suppliers[0]).toMatchObject({ dueDay: 5, latest: null });
    expect(infraErrorText("secret_missing")).toMatch(/credencial/);
    expect(infraErrorText("github_org_403")).toMatch(/recusou/);
  });
});
