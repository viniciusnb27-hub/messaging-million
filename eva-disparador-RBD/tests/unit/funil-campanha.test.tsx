import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, render, screen, within } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { FunilCampanhaPanel } from "@/components/eva/ads/FunilCampanhaPanel";
import {
  fetchFunilCampanhaReport,
  funnelCount,
  funnelMoney,
  parseFunilCampanhaReport,
  SEM_MEDICAO,
} from "@/lib/eva/funil-campanha";

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/integrations/supabase/rpc", () => ({
  rawRpc: (name: string, args: unknown) => mocks.rpc(name, args),
}));

class ResizeObserverStub {
  observe() {}
  unobserve() {}
  disconnect() {}
}
vi.stubGlobal("ResizeObserver", ResizeObserverStub);

afterEach(() => {
  cleanup();
  mocks.rpc.mockReset();
});

const report = {
  enabled: true,
  period: { start: "2026-10-08", end: "2026-11-06" },
  measured: { site: true, spend: true },
  rows: [
    {
      id: "9001",
      name: "Telemedicina Leads",
      spend_cents: 10000,
      link_clicks: 120,
      visits: 1193,
      whatsapp_clicks: 7,
      leads: 5,
      pix_generated: 2,
      paid: 1,
      cac_cents: 10000,
    },
    {
      id: "9002",
      name: "Sem venda",
      spend_cents: 3000,
      link_clicks: 20,
      visits: null,
      whatsapp_clicks: null,
      leads: 0,
      pix_generated: 0,
      paid: 0,
      cac_cents: null,
    },
  ],
  totals: {
    spend_cents: 13000,
    link_clicks: 140,
    visits: null,
    whatsapp_clicks: null,
    leads: 5,
    pix_generated: 2,
    paid: 1,
    cac_cents: 13000,
  },
};

function mount() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <FunilCampanhaPanel empresaId="empresa-1" />
    </QueryClientProvider>,
  );
}

describe("funil por campanha: dados", () => {
  it("nulo vira 'sem medição' e zero medido continua zero", () => {
    expect(funnelCount(null)).toBe(SEM_MEDICAO);
    expect(funnelCount(0)).toBe("0");
    expect(funnelMoney(null)).toBe(SEM_MEDICAO);
    expect(funnelMoney(10000)).toContain("100,00");
  });

  it("flag desligada ou resposta estranha não vira painel", () => {
    expect(parseFunilCampanhaReport({ enabled: false })).toEqual({ enabled: false });
    expect(parseFunilCampanhaReport(null)).toEqual({ enabled: false });
  });

  it("não inventa número: campo ausente fica nulo", () => {
    const parsed = parseFunilCampanhaReport(report);
    expect(parsed.enabled).toBe(true);
    if (!parsed.enabled) return;
    expect(parsed.rows[1]).toMatchObject({ visits: null, whatsappClicks: null, cacCents: null });
    expect(parsed.rows[0]).toMatchObject({ visits: 1193, whatsappClicks: 7, cacCents: 10000 });
  });

  it("sem a migration ou sem permissão o painel simplesmente não existe", async () => {
    mocks.rpc.mockResolvedValueOnce({ data: null, error: { code: "PGRST202" } });
    expect(await fetchFunilCampanhaReport("e", "2026-11-01", "2026-11-06")).toEqual({
      enabled: false,
    });
    mocks.rpc.mockResolvedValueOnce({ data: null, error: { code: "42501" } });
    expect(await fetchFunilCampanhaReport("e", "2026-11-01", "2026-11-06")).toEqual({
      enabled: false,
    });
    mocks.rpc.mockResolvedValueOnce({ data: null, error: { code: "XX000" } });
    await expect(fetchFunilCampanhaReport("e", "2026-11-01", "2026-11-06")).rejects.toThrow(
      "Não foi possível carregar",
    );
  });
});

describe("funil por campanha: painel", () => {
  it("mostra do gasto ao pago por campanha e 'sem medição' onde não há dado", async () => {
    mocks.rpc.mockResolvedValue({ data: report, error: null });
    mount();
    const panel = await screen.findByTestId("funil-campanha");
    expect(mocks.rpc).toHaveBeenCalledWith(
      "eva_funil_campanha_report",
      expect.objectContaining({ p_empresa_id: "empresa-1" }),
    );
    for (const heading of [
      "Gasto",
      "Visitas",
      "Cliques no WhatsApp",
      "Leads",
      "PIX gerado",
      "Pagos",
      "CAC",
    ])
      expect(within(panel).getByRole("columnheader", { name: heading })).toBeTruthy();
    const first = within(panel).getByRole("row", { name: /Telemedicina Leads/ });
    expect(within(first).getByText("1.193")).toBeTruthy();
    expect(within(first).getByText("7")).toBeTruthy();
    const second = within(panel).getByRole("row", { name: /Sem venda/ });
    expect(within(second).getAllByText(SEM_MEDICAO).length).toBe(3);
    const total = within(panel).getByRole("row", { name: /Total/ });
    expect(within(total).getAllByText(SEM_MEDICAO).length).toBe(2);
  });

  it("flag desligada: não mostra nada", async () => {
    mocks.rpc.mockResolvedValue({ data: { enabled: false }, error: null });
    const { container } = mount();
    await vi.waitFor(() => expect(mocks.rpc).toHaveBeenCalled());
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(container.querySelector("[data-testid='funil-campanha']")).toBeNull();
    expect(screen.queryByText("Funil por campanha")).toBeNull();
  });
});
