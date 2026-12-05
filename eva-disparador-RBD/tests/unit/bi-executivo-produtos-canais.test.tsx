import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ChannelReturnPanel } from "@/components/eva/ChannelReturnPanel";
import { ConsolidatedBiPanel } from "@/components/eva/ConsolidatedBiPanel";
import { buildProductCards, otherProductsSummary, productHasData } from "@/lib/eva/bi-products";
import { groupRoasByChannel, type RoasRow } from "@/lib/eva/roas";
import type { EvaClevelBiProduct } from "@/lib/eva/v11/read-models";

const state = vi.hoisted(() => ({
  products: [] as unknown[],
  roas: [] as unknown[],
  roasError: false,
}));

vi.mock("@/lib/eva/v11/api", () => ({
  useEvaV11ReadModel: ({ name }: { name: string }) => ({
    isLoading: false,
    isError: false,
    data:
      name === "eva_clevel_bi_by_product"
        ? {
            periodStart: "2026-10-01",
            periodEnd: "2026-10-01",
            calculatedAt: new Date().toISOString(),
            products: state.products,
          }
        : { customers: [] },
  }),
  callEvaV11Command: () => Promise.resolve({}),
}));

vi.mock("@/integrations/supabase/client", () => ({
  supabase: {
    rpc: () =>
      state.roasError
        ? Promise.resolve({ data: null, error: { message: "sem acesso" } })
        : Promise.resolve({
            data: { period: { start: "2026-10-01", end: "2026-10-31" }, rows: state.roas },
            error: null,
          }),
  },
}));

const zero = { billedCents: 0, receivedCents: 0, openCents: 0, overdueCents: 0 };
function product(overrides: Partial<EvaClevelBiProduct>): EvaClevelBiProduct {
  return {
    productId: "p",
    productCode: "MOBIMEDICAL",
    productName: "MobiMedical",
    yattaRevenue: zero,
    customerVolume: zero,
    activeContracts: 0,
    newContracts: 0,
    cancelledContracts: 0,
    customers: 0,
    usageQuantity: 0,
    customerGmvCents: 0,
    ...overrides,
  };
}
function roasRow(overrides: Partial<RoasRow>): RoasRow {
  return {
    channel: "ANUNCIO_META",
    campaignKey: "",
    campaignName: null,
    costCenter: "",
    spendCents: 0,
    leads: 0,
    conversations: 0,
    trials: null,
    signups: 0,
    sales: 0,
    revenueCents: 0,
    aiCostCents: 0,
    channelCostCents: 0,
    cplCents: null,
    cacCents: null,
    roas: null,
    ltvEstimatedCents: null,
    ...overrides,
  };
}
function wrap(node: React.ReactNode) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(<QueryClientProvider client={client}>{node}</QueryClientProvider>);
}

describe("produtos lado a lado", () => {
  it("sempre devolve os 3 produtos, na ordem da Diretoria", () => {
    const cards = buildProductCards([]);
    expect(cards.map((card) => card.code)).toEqual(["MOBIMEDICAL", "MOBIPEDIDOS", "FREEMOBI"]);
    expect(cards.every((card) => card.state === "preparacao")).toBe(true);
  });

  it("produto sem movimento é 'em preparação'; com contrato ou dinheiro tem dados", () => {
    expect(productHasData(product({}))).toBe(false);
    expect(productHasData(product({ activeContracts: 1 }))).toBe(true);
    expect(productHasData(product({ yattaRevenue: { ...zero, openCents: 100 } }))).toBe(true);
    expect(productHasData(null)).toBe(false);
  });

  it("junta o que está fora dos 3 produtos sem inventar movimento", () => {
    expect(otherProductsSummary([product({ productCode: "SEM_PRODUTO" })])).toBeNull();
    expect(
      otherProductsSummary([
        product({
          productCode: "SEM_PRODUTO",
          activeContracts: 1,
          customers: 1,
          yattaRevenue: { ...zero, receivedCents: 3990 },
        }),
      ]),
    ).toEqual({ receivedCents: 3990, activeContracts: 1, customers: 1 });
  });
});

describe("BI executivo: cartões de produto", () => {
  beforeEach(() => {
    state.products = [];
  });
  afterEach(() => cleanup());

  it("mostra Em preparação, e não zero, nos produtos sem dado", () => {
    state.products = [
      product({
        activeContracts: 1,
        customers: 1,
        yattaRevenue: { ...zero, receivedCents: 3990, billedCents: 3990 },
      }),
    ];
    wrap(<ConsolidatedBiPanel monthStart="2026-10-01" />);
    const medical = screen.getByTestId("bi-produto-MOBIMEDICAL");
    expect(
      within(medical)
        .getByText("Recebido no mês")
        .nextElementSibling?.textContent?.replace(/\s/g, " "),
    ).toBe("R$ 39,90");
    // clientes e contratos batem: 1 contrato ativo = 1 cliente (antes aparecia 0 cliente(s))
    expect(within(medical).getByText("Clientes").nextElementSibling?.textContent).toBe("1");
    expect(within(medical).getByText("Contratos ativos").nextElementSibling?.textContent).toBe("1");
    for (const code of ["MOBIPEDIDOS", "FREEMOBI"]) {
      const card = screen.getByTestId(`bi-produto-${code}`);
      expect(within(card).getByText("Em preparação")).toBeInTheDocument();
      expect(within(card).queryByText(/R\$\s0,00/)).toBeNull();
    }
  });

  it("não usa texto técnico", () => {
    wrap(<ConsolidatedBiPanel monthStart="2026-10-01" />);
    expect(document.body.textContent).not.toMatch(/Asaas|Yatta|product_tenant|Recalcular/);
  });
});

describe("retorno por canal", () => {
  afterEach(() => cleanup());

  it("agrupa campanhas por canal e calcula CAC e ROAS pelas somas", () => {
    const channels = groupRoasByChannel([
      roasRow({ campaignKey: "a", spendCents: 10_000, leads: 4, sales: 1, revenueCents: 30_000 }),
      roasRow({ campaignKey: "b", spendCents: 10_000, leads: 6, sales: 3, revenueCents: 10_000 }),
      roasRow({ channel: "LANDING", leads: 2, sales: 1, revenueCents: 5_000 }),
      roasRow({ channel: "SITE", leads: 1 }),
    ]);
    const meta = channels.find((channel) => channel.code === "ANUNCIO_META");
    expect(meta?.totals.revenueCents).toBe(40_000);
    expect(meta?.totals.sales).toBe(4);
    expect(meta?.totals.roas).toBe(2);
    expect(meta?.totals.cacCents).toBe(5_000);
    const site = channels.find((channel) => channel.code === "SITE");
    expect(site?.totals.leads).toBe(3);
    expect(site?.totals.roas).toBeNull();
    expect(channels.slice(0, 9).map((channel) => channel.label)).toEqual([
      "Meta Ads",
      "Google Ads",
      "Site",
      "WhatsApp",
      "Indicação",
      "Revenda",
      "Franquia",
      "Importação LSX",
      "Vendedor",
    ]);
  });

  it("canal fora da lista só entra com movimento", () => {
    const withExtra = groupRoasByChannel([roasRow({ channel: "NAO_INFORMADO", leads: 2 })]);
    expect(withExtra.some((channel) => channel.code === "NAO_INFORMADO")).toBe(true);
    const without = groupRoasByChannel([roasRow({ channel: "OUTRO" })]);
    expect(without.some((channel) => channel.code === "OUTRO")).toBe(false);
  });

  it("lista os canais com movimento e junta os parados numa linha", async () => {
    state.roasError = false;
    state.roas = [
      {
        channel: "ANUNCIO_META",
        campaign_key: "1",
        spend_cents: 10_000,
        leads: 5,
        sales: 2,
        revenue_cents: 25_000,
        cac_cents: 5_000,
        roas: 2.5,
      },
      { channel: "INDICACAO", campaign_key: "", leads: 3, sales: 1, revenue_cents: 8_000 },
    ];
    wrap(<ChannelReturnPanel empresaId="e1" start="2026-10-01" end="2026-10-31" />);
    await waitFor(() => expect(screen.getAllByTestId("canal-linha")).toHaveLength(2));
    const meta = screen.getAllByTestId("canal-linha")[0];
    expect(within(meta).getByText("Meta Ads")).toBeInTheDocument();
    expect(within(meta).getByText(/R\$\s250,00/)).toBeInTheDocument();
    expect(within(meta).getByText("2,50x")).toBeInTheDocument();
    expect(screen.getByText(/Sem movimento no mês: .*Google Ads.*Vendedor/)).toBeInTheDocument();
  });

  it("estado vazio explica sem número falso; erro não quebra a tela", async () => {
    state.roasError = false;
    state.roas = [];
    wrap(<ChannelReturnPanel empresaId="e1" start="2026-10-01" end="2026-10-31" />);
    await screen.findByText(/Ainda não há contatos nem gasto por canal/);
    cleanup();
    state.roasError = true;
    wrap(<ChannelReturnPanel empresaId="e1" start="2026-10-01" end="2026-10-31" />);
    await screen.findByText(/Não foi possível carregar o retorno por canal/);
  });
});
