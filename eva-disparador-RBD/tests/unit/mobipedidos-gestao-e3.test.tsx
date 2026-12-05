import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import HealthTab from "@/components/eva/mobipedidos-gestao/HealthTab";
import OnboardingTab from "@/components/eva/mobipedidos-gestao/OnboardingTab";
import PendenciesTab from "@/components/eva/mobipedidos-gestao/PendenciesTab";
import { StoreChannelsCard } from "@/components/eva/mobipedidos-gestao/StoreChannelsCard";
import { MOBIPEDIDOS_GESTAO_TABS } from "@/components/eva/mobipedidos-gestao/Shell";

class ResizeObserverStub {
  observe() {}
  unobserve() {}
  disconnect() {}
}
vi.stubGlobal("ResizeObserver", ResizeObserverStub);

const mocks = vi.hoisted(() => {
  const calls: Record<string, ReturnType<typeof vi.fn>> = {
    eva_mobipedidos_backoffice_onboarding: vi.fn(),
    eva_mobipedidos_backoffice_pendencies: vi.fn(),
    eva_mobipedidos_backoffice_health: vi.fn(),
    eva_mobipedidos_backoffice_health_stores: vi.fn(),
    eva_mobipedidos_backoffice_store_channels: vi.fn(),
  };
  return { calls, rpc: (name: string, args?: unknown) => calls[name](args) };
});

vi.mock("@/lib/eva/rpc", () => ({ createRpcCaller: () => mocks.rpc }));

function renderWithClient(node: React.ReactNode) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter>{node}</MemoryRouter>
    </QueryClientProvider>,
  );
}

afterEach(() => {
  cleanup();
  Object.values(mocks.calls).forEach((fn) => fn.mockReset());
});

const steps = {
  provisioned: true,
  menu_published: true,
  hours: false,
  zone: false,
  accepting: true,
  first_order: false,
  first_paid_order: false,
};

describe("Gestão MobiPedidos E3", () => {
  it("lists the tabs with Assinaturas between Lojas and Pendências", () => {
    const labels = MOBIPEDIDOS_GESTAO_TABS.map((tab) => tab.label);
    expect(labels).toEqual([
      "Visão geral",
      "Implantação",
      "Lojas",
      "Assinaturas",
      "Pendências",
      "Saúde",
    ]);
  });

  it("shows the onboarding funnel and the next step per store", async () => {
    mocks.calls.eva_mobipedidos_backoffice_onboarding.mockResolvedValue({
      generated_at: "2026-11-06T12:00:00Z",
      total_steps: 7,
      summary: {
        stores: 2,
        ready: 0,
        provisioned: 2,
        menu_published: 1,
        hours: 0,
        zone: 0,
        accepting: 1,
        first_order: 0,
        first_paid_order: 0,
      },
      items: [
        {
          restaurant_id: "r1",
          name: "Pizzaria Boa",
          slug: "pizzaria-boa",
          created_at: "2026-11-01T12:00:00Z",
          steps,
          done: 3,
          total: 7,
          ready: false,
          next_step: "hours",
        },
      ],
    });
    renderWithClient(<OnboardingTab />);
    expect(await screen.findAllByText("Pizzaria Boa")).toBeTruthy();
    expect(screen.getAllByText("Cadastrar o horário de funcionamento")).toBeTruthy();
    expect(screen.getAllByText("Faltam etapas")).toBeTruthy();
    expect(screen.getAllByText("Pizzaria Boa")[0].closest("a")?.getAttribute("href")).toBe(
      "/mobipedidos/lojas/r1",
    );
    expect(screen.getByText(/primeiro acesso do lojista/)).toBeTruthy();
  });

  it("explains an empty onboarding instead of leaving it blank", async () => {
    mocks.calls.eva_mobipedidos_backoffice_onboarding.mockResolvedValue({
      generated_at: "2026-11-06T12:00:00Z",
      total_steps: 7,
      summary: {
        stores: 0,
        ready: 0,
        provisioned: 0,
        menu_published: 0,
        hours: 0,
        zone: 0,
        accepting: 0,
        first_order: 0,
        first_paid_order: 0,
      },
      items: [],
    });
    renderWithClient(<OnboardingTab />);
    expect(await screen.findByText("Nenhuma loja para implantar")).toBeTruthy();
  });

  it("shows no-access on the pendencies tab", async () => {
    mocks.calls.eva_mobipedidos_backoffice_pendencies.mockRejectedValue(
      new Error("MP-BACKOFFICE-403"),
    );
    renderWithClient(<PendenciesTab />);
    expect(await screen.findByText("Você não tem acesso à gestão do MobiPedidos.")).toBeTruthy();
  });

  it("lists pendencies with severity, store link and code-only labels", async () => {
    mocks.calls.eva_mobipedidos_backoffice_pendencies.mockResolvedValue({
      generated_at: "2026-11-06T12:00:00Z",
      counts: { critical: 1, warning: 1, info: 0 },
      items: [
        {
          kind: "payment_review",
          severity: "critical",
          restaurant_id: "r1",
          name: "Pizzaria Boa",
          count: 2,
          since: "2026-11-05T12:00:00Z",
        },
        {
          kind: "no_menu",
          severity: "warning",
          restaurant_id: "r2",
          name: "Sushi Leste",
          count: 1,
          since: null,
        },
      ],
    });
    renderWithClient(<PendenciesTab />);
    expect(await screen.findAllByText("Pagamento Pix em revisão")).toBeTruthy();
    expect(screen.getAllByText("Crítico")).toBeTruthy();
    expect(screen.getAllByText("Sushi Leste")[0].closest("a")?.getAttribute("href")).toBe(
      "/mobipedidos/lojas/r2",
    );
    expect(screen.getAllByText("sem dado").length).toBeGreaterThan(0);
  });

  it("shows a clear empty state when nothing is pending", async () => {
    mocks.calls.eva_mobipedidos_backoffice_pendencies.mockResolvedValue({
      generated_at: "2026-11-06T12:00:00Z",
      counts: { critical: 0, warning: 0, info: 0 },
      items: [],
    });
    renderWithClient(<PendenciesTab />);
    expect(await screen.findByText("Nada pendente")).toBeTruthy();
  });

  it("shows health per store and never paints a store without orders as green", async () => {
    mocks.calls.eva_mobipedidos_backoffice_health.mockResolvedValue({
      generated_at: "2026-11-06T12:00:00Z",
      billable_queue: { pending: 0, failed: 0, oldest_pending_at: null },
      provisioning: { failed_24h: 0, pending: 0 },
      orders_24h: { created: 0, cancelled: 0 },
    });
    mocks.calls.eva_mobipedidos_backoffice_health_stores.mockResolvedValue({
      generated_at: "2026-11-06T12:00:00Z",
      items: [
        {
          restaurant_id: "r1",
          name: "Pizzaria Boa",
          level: "attention",
          reasons: ["delivery_failed"],
          last_order_at: "2026-11-05T12:00:00Z",
          orders_7d: 4,
          cancelled_7d: 0,
          billable_failed: 0,
          billable_pending: 0,
          payment_review: 0,
          delivery_failed_7d: 1,
        },
        {
          restaurant_id: "r2",
          name: "Sushi Leste",
          level: "no_data",
          reasons: [],
          last_order_at: null,
          orders_7d: 0,
          cancelled_7d: 0,
          billable_failed: 0,
          billable_pending: 0,
          payment_review: 0,
          delivery_failed_7d: 0,
        },
      ],
    });
    renderWithClient(<HealthTab />);
    expect(await screen.findAllByText("chamada do motoboy falhou")).toBeTruthy();
    expect(screen.getAllByText("ainda sem pedidos para avaliar")).toBeTruthy();
    expect(screen.getAllByText("Sem dado")).toBeTruthy();
  });

  it("shows the gateway and Freemobi state of a store without secrets", async () => {
    mocks.calls.eva_mobipedidos_backoffice_store_channels.mockResolvedValue({
      generated_at: "2026-11-06T12:00:00Z",
      payment: {
        flag_enabled: false,
        ready: false,
        configured: true,
        gateway: "asaas",
        environment: "sandbox",
        pix_enabled: true,
        account_status: "draft",
        api_key_set: false,
        webhook_token_set: false,
        charges_30d: { paid: 3, review: 1 },
        refunds_failed: 0,
      },
      freemobi: {
        flag_enabled: false,
        configured: true,
        enabled: true,
        dispatch_mode: "manual",
        fallback_mode: "pickup_only",
        pickup_address_set: true,
        credentials_set: false,
        quotes_30d: 5,
        dispatches_30d: { request_failed: 1 },
        needs_merchant_action: 0,
        last_dispatch_at: null,
        last_error_code: "timeout",
      },
    });
    renderWithClient(<StoreChannelsCard restaurantId="r1" />);
    expect(await screen.findByText("Pix do consumidor")).toBeTruthy();
    expect(screen.getByText("Asaas")).toBeTruthy();
    expect(screen.getByText("Teste")).toBeTruthy();
    expect(screen.getByText("Pagas: 3 · Em revisão: 1")).toBeTruthy();
    expect(screen.getByText("Entrega Freemobi")).toBeTruthy();
    expect(screen.getByText("Só retirada")).toBeTruthy();
    expect(screen.getByText("Falharam: 1")).toBeTruthy();
    expect(screen.getByText("timeout")).toBeTruthy();
    await waitFor(() =>
      expect(mocks.calls.eva_mobipedidos_backoffice_store_channels).toHaveBeenCalled(),
    );
  });
});
