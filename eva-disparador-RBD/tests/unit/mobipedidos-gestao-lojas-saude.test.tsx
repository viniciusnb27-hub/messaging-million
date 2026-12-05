import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import HealthTab from "@/components/eva/mobipedidos-gestao/HealthTab";
import {
  ordersLevel,
  provisioningLevel,
  queueLevel,
} from "@/components/eva/mobipedidos-gestao/StoreHealthRules";
import StoreDetailPage from "@/components/eva/mobipedidos-gestao/StoreDetailPage";
import StoresTab from "@/components/eva/mobipedidos-gestao/StoresTab";
import {
  ageLabel,
  usageLevel,
  usagePercent,
} from "@/components/eva/mobipedidos-gestao/StoreFormat";

class ResizeObserverStub {
  observe() {}
  unobserve() {}
  disconnect() {}
}
vi.stubGlobal("ResizeObserver", ResizeObserverStub);

const mocks = vi.hoisted(() => {
  const stores = vi.fn();
  const store = vi.fn();
  const health = vi.fn();
  const byName: Record<string, (args?: unknown) => unknown> = {
    eva_mobipedidos_backoffice_stores: stores,
    eva_mobipedidos_backoffice_store: store,
    eva_mobipedidos_backoffice_health: health,
    eva_mobipedidos_backoffice_health_stores: () => ({
      generated_at: "2026-11-06T12:00:00Z",
      items: [],
    }),
    eva_mobipedidos_backoffice_store_channels: () => {
      throw new Error("sem canais neste teste");
    },
  };
  return { stores, store, health, rpc: (name: string, args?: unknown) => byName[name](args) };
});

vi.mock("@/lib/eva/rpc", () => ({ createRpcCaller: () => mocks.rpc }));

function row(overrides: Record<string, unknown> = {}) {
  return {
    restaurant_id: "r1",
    name: "Pizzaria Boa",
    slug: "pizzaria-boa",
    plan_code: "FREE",
    orders_month: 45,
    orders_limit: 50,
    menu_version: 3,
    menu_published_at: "2026-10-30T12:00:00Z",
    accepting_orders: true,
    last_order_at: null,
    provision_status: "failed",
    eva_customer_id: "c1",
    ...overrides,
  };
}

function mount(ui: React.ReactNode, path = "/") {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter initialEntries={[path]}>
        <Routes>
          <Route path="/" element={ui} />
          <Route path="/mobipedidos/lojas/:restaurantId" element={ui} />
        </Routes>
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

beforeEach(() => vi.clearAllMocks());
afterEach(cleanup);

describe("regras de uso e saúde", () => {
  it("uso: 80% é aviso e acima do limite é alerta", () => {
    expect(usageLevel(39, 50, "FREE")).toBe("ok");
    expect(usageLevel(40, 50, "FREE")).toBe("warn");
    expect(usageLevel(50, 50, "FREE")).toBe("over");
    expect(usageLevel(60, 50, "COMPLETO")).toBe("ok");
    expect(usageLevel(45, 50, "IA")).toBe("ok");
    expect(usageLevel(10, null, "FREE")).toBe("none");
    expect(usagePercent(80, 50)).toBe(100);
  });

  it("saúde: limiares verde, amarelo e vermelho", () => {
    const now = Date.parse("2026-11-03T12:00:00Z");
    const ago = (min: number) => new Date(now - min * 60_000).toISOString();
    expect(queueLevel(0, 0, null, now).tone).toBe("success");
    expect(queueLevel(2, 0, ago(10), now).tone).toBe("success");
    expect(queueLevel(2, 0, ago(45), now).tone).toBe("warning");
    expect(queueLevel(2, 0, ago(400), now).tone).toBe("danger");
    expect(queueLevel(0, 1, null, now).tone).toBe("danger");
    expect(provisioningLevel(0, 0).tone).toBe("success");
    expect(provisioningLevel(0, 3).tone).toBe("warning");
    expect(provisioningLevel(1, 0).tone).toBe("danger");
    expect(ordersLevel(5, 5).tone).toBe("success");
    expect(ordersLevel(20, 5).tone).toBe("warning");
    expect(ageLabel(null)).toBe("sem dado");
  });
});

describe("StoresTab", () => {
  it("lista lojas, mostra alerta de uso e links", async () => {
    mocks.stores.mockResolvedValue({ items: [row()], next_cursor: null });
    mount(<StoresTab />);
    expect((await screen.findAllByText("Pizzaria Boa")).length).toBeGreaterThan(0);
    expect(screen.getAllByText(/perto do limite/).length).toBeGreaterThan(0);
    expect(screen.getAllByText("nenhum pedido").length).toBeGreaterThan(0);
    const crm = screen.getAllByRole("link", { name: /Ver cliente no CRM/ })[0];
    expect(crm.getAttribute("href")).toBe("/crm/clientes/c1");
    const pub = screen.getAllByRole("link", { name: /Link público/ })[0];
    expect(pub.getAttribute("href")).toBe("https://pedidos.yattatecnologia.com/store/pizzaria-boa");
  });

  it("lê o filtro da URL e carrega mais pelo cursor", async () => {
    mocks.stores
      .mockResolvedValueOnce({ items: [row()], next_cursor: "abc" })
      .mockResolvedValueOnce({
        items: [row({ restaurant_id: "r2", name: "Lanches do Zé", eva_customer_id: null })],
        next_cursor: null,
      });
    mount(<StoresTab />, "/?filtro=paused&q=piz");
    await screen.findAllByText("Pizzaria Boa");
    expect(mocks.stores).toHaveBeenCalledWith({
      p_search: "piz",
      p_filter: "paused",
      p_cursor: null,
      p_limit: 50,
    });
    fireEvent.click(screen.getByRole("button", { name: "Carregar mais" }));
    await screen.findAllByText("Lanches do Zé");
    expect(mocks.stores).toHaveBeenLastCalledWith({
      p_search: "piz",
      p_filter: "paused",
      p_cursor: "abc",
      p_limit: 50,
    });
    await waitFor(() => expect(screen.queryByRole("button", { name: "Carregar mais" })).toBeNull());
  });

  it("mostra vazio e sem acesso", async () => {
    mocks.stores.mockResolvedValueOnce({ items: [], next_cursor: null });
    mount(<StoresTab />);
    expect(await screen.findByText("Nenhuma loja encontrada")).toBeTruthy();
    cleanup();
    mocks.stores.mockRejectedValueOnce(new Error("MP-BACKOFFICE-403"));
    mount(<StoresTab />);
    expect(await screen.findByText("Você não tem acesso à gestão do MobiPedidos.")).toBeTruthy();
  });
});

describe("StoreDetailPage", () => {
  it("mostra 404 com estado vazio", async () => {
    mocks.store.mockRejectedValue(new Error("MP-BACKOFFICE-404"));
    mount(<StoreDetailPage />, "/mobipedidos/lojas/zzz");
    expect(await screen.findByText("Loja não encontrada")).toBeTruthy();
  });

  it("mostra plano, equipe, zonas e null como sem dado", async () => {
    mocks.store.mockResolvedValue({
      store: { ...row({ provision_status: "applied" }), created_at: "2026-10-01T10:00:00Z" },
      entitlement: null,
      provisioning: [{ at: "2026-10-01T10:00:00Z", status: "applied", detail: null }],
      team: { merchant_owner: 1, merchant_admin: 0, manager: 2, staff: 3 },
      hours: [{ weekday: 1, opens: "11:00", closes: "23:00" }],
      zones: [{ name: "Centro", fee_cents: 500, min_order_cents: 2000, eta_minutes: null }],
      billable_month: { billable: 7, reversed: 1 },
      orders_by_day: [],
    });
    mount(<StoreDetailPage />, "/mobipedidos/lojas/r1");
    expect(await screen.findByRole("heading", { name: "Pizzaria Boa" })).toBeTruthy();
    expect(screen.getByText("Centro")).toBeTruthy();
    expect(screen.getByText(/prazo sem dado/)).toBeTruthy();
    expect(screen.getByText("11:00 às 23:00")).toBeTruthy();
    expect(screen.getByText("Segunda")).toBeTruthy();
    expect(screen.getByText("Nenhum pedido no período.")).toBeTruthy();
  });
});

describe("HealthTab", () => {
  it("mostra fila, provisionamento e pedidos com selo", async () => {
    mocks.health.mockResolvedValue({
      generated_at: "2026-11-03T12:00:00Z",
      billable_queue: { pending: 0, failed: 2, oldest_pending_at: null },
      provisioning: { failed_24h: 0, pending: 0 },
      orders_24h: { created: 12, cancelled: 1 },
    });
    mount(<HealthTab />);
    expect(await screen.findByText("Fila de faturáveis")).toBeTruthy();
    expect(screen.getByText("Crítico")).toBeTruthy();
    expect(screen.getAllByText("Em dia")).toHaveLength(2);
    expect(screen.getByText("sem dado")).toBeTruthy();
  });

  it("mostra vazio com resposta incompleta", async () => {
    mocks.health.mockResolvedValue({});
    mount(<HealthTab />);
    expect(await screen.findByText("Sem dados de saúde")).toBeTruthy();
  });

  it("mostra erro com nova tentativa", async () => {
    mocks.health.mockRejectedValue(new Error("boom"));
    mount(<HealthTab />);
    expect(await screen.findByRole("button", { name: /Tentar novamente/ })).toBeTruthy();
  });
});
