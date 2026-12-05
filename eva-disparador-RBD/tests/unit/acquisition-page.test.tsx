import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import AcquisitionV11Page from "@/pages/v11/AcquisitionV11Page";

class ResizeObserverStub {
  observe() {}
  unobserve() {}
  disconnect() {}
}
vi.stubGlobal("ResizeObserver", ResizeObserverStub);

const mocks = vi.hoisted(() => ({ report: { rows: [] as unknown[] } }));

vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({
    isLoading: false,
    data: { empresaId: "empresa-1", ownerCLevel: true },
  }),
}));
vi.mock("@/stores/authStore", () => ({ useAuthStore: () => ({ user: { id: "u1" } }) }));
vi.mock("@/components/eva/MetaAdsPanel", () => ({ MetaAdsPanel: () => <p>meta-panel</p> }));
vi.mock("@/lib/eva/funil-campanha", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/eva/funil-campanha")>()),
  fetchFunilCampanhaReport: vi.fn(async () => ({ enabled: false })),
}));
vi.mock("@/lib/eva/meta-ads", () => ({
  fetchMetaAdsReport: vi.fn(async () => ({ assets: [] })),
}));
vi.mock("@/lib/eva/roas", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/eva/roas")>();
  return {
    ...actual,
    fetchRoasReport: vi.fn(async () => actual.parseRoasReport(mocks.report)),
  };
});

function mount() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter>
        <AcquisitionV11Page />
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

afterEach(() => {
  cleanup();
  mocks.report = { rows: [] };
});

describe("Aquisição como painel de anúncios", () => {
  it("sem conta de anúncio mostra o estado vazio com atalho para Integrações", async () => {
    mount();
    expect(await screen.findByText("Nenhuma conta de anúncio conectada")).toBeTruthy();
    const link = screen.getByRole("link", { name: "Conectar em Integrações" });
    expect(link.getAttribute("href")).toBe("/integracoes");
    expect(screen.queryByText("Contatos recentes")).toBeNull();
    expect(screen.queryByText("Meta Pixel")).toBeNull();
    expect(screen.queryByText(/Como configurar/)).toBeNull();
  });

  it("com gasto mostra os KPIs, o funil e a tabela por canal", async () => {
    mocks.report = {
      rows: [
        {
          channel: "ANUNCIO_META",
          campaign_key: "c1",
          campaign_name: "Campanha 1",
          cost_center: "",
          spend_cents: 100000,
          leads: 20,
          conversations: 10,
          trials: null,
          signups: 3,
          sales: 4,
          revenue_cents: 240000,
          ai_cost_cents: 0,
        },
      ],
    };
    mount();
    const roas = await screen.findByTestId("ads-kpi-roas");
    expect(roas.textContent).toContain("2.40x");
    expect(screen.getByTestId("ads-kpi-cpl").textContent).toMatch(/50,00/);
    expect(screen.getByTestId("ads-funnel").textContent).toContain("Vendas");
    expect(screen.getByTestId("ads-table-channel").textContent).toContain("Meta Ads");
    expect(screen.queryByTestId("ads-empty-state")).toBeNull();
  });

  it("os links de rastreio ficam numa aba e geram o link com UTM", async () => {
    mount();
    const tab = await screen.findByRole("tab", { name: "Links de rastreio" });
    fireEvent.mouseDown(tab, { button: 0 });
    fireEvent.click(tab);
    fireEvent.change(await screen.findByLabelText("Campanha"), { target: { value: "mei_out" } });
    fireEvent.change(screen.getByLabelText("WhatsApp da Eva"), {
      target: { value: "41999999999" },
    });
    await waitFor(() =>
      expect((screen.getByTestId("acq-whatsapp-link") as HTMLTextAreaElement).value).toContain(
        "mei_out",
      ),
    );
  });
});
