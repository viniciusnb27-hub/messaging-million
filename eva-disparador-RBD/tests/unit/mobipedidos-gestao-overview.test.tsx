import { cleanup, render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import MobiPedidosGestaoV11Page, {
  formatMobiPedidosGmv,
  mobiPedidosPlanLabel,
} from "@/pages/v11/MobiPedidosGestaoV11Page";
import type { MobiPedidosOverview } from "@/lib/eva/mobipedidos-backoffice";

const state = vi.hoisted(() => ({
  value: {} as { data?: unknown; error?: unknown; isLoading?: boolean; refetch?: () => void },
  pendencies: undefined as unknown,
}));

vi.mock("@/lib/eva/mobipedidos-backoffice", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/eva/mobipedidos-backoffice")>()),
  useMobiPedidosOverview: () => ({ refetch: vi.fn(), ...state.value }),
  useMobiPedidosPendencies: () => ({ data: state.pendencies }),
}));

const overview: MobiPedidosOverview = {
  generated_at: "2026-11-03T12:00:00Z",
  stores: { total: 12, menu_published: 9, accepting_orders: 7, paused: 2, idle_7d: 3 },
  orders: { today: 5, month: 140 },
  gmv_month_cents: 1234567,
  plans: [
    { plan_code: "FREE", stores: 8 },
    { plan_code: "COMPLETO", stores: 4 },
  ],
  free_limit: { near: 2, over: 1, threshold_pct: 80 },
};

function renderPage() {
  return render(
    <MemoryRouter>
      <MobiPedidosGestaoV11Page />
    </MemoryRouter>,
  );
}

afterEach(() => {
  cleanup();
  state.value = {};
  state.pendencies = undefined;
});

describe("Gestão MobiPedidos — Visão geral", () => {
  it("formats money and plans", () => {
    expect(formatMobiPedidosGmv(1234567).replace(/\s/g, " ")).toBe("R$ 12.345,67");
    expect(mobiPedidosPlanLabel("FREE")).toBe("Free");
    expect(mobiPedidosPlanLabel(null)).toBe("Sem plano");
  });

  it("shows loading", () => {
    state.value = { isLoading: true };
    renderPage();
    expect(screen.getByRole("status")).toBeTruthy();
  });

  it("shows numbers, GMV note, plans and Free alert links", () => {
    state.value = { data: overview };
    renderPage();
    expect(screen.getByText("Paradas há 7 dias")).toBeTruthy();
    expect(screen.getByText("140")).toBeTruthy();
    expect(screen.getByText(/não é receita da Yatta/)).toBeTruthy();
    expect(screen.getByText("Lojas por plano")).toBeTruthy();
    expect(screen.getByText("Ver acima do limite").closest("a")?.getAttribute("href")).toBe(
      "/mobipedidos/lojas?filtro=free_over",
    );
    expect(screen.getByText("Ver perto do limite").closest("a")?.getAttribute("href")).toBe(
      "/mobipedidos/lojas?filtro=free_near",
    );
  });

  it("hides the Free alert when nobody is near the limit", () => {
    state.value = { data: { ...overview, free_limit: { near: 0, over: 0, threshold_pct: 80 } } };
    renderPage();
    expect(screen.queryByText("Plano Free no limite de pedidos")).toBeNull();
  });

  it("keeps the numbers and shows the first steps without stores", () => {
    state.value = {
      data: { ...overview, stores: { ...overview.stores, total: 0 }, plans: [] },
    };
    renderPage();
    expect(screen.getByText("Ainda não há lojas")).toBeTruthy();
    expect(screen.getByText("Pedidos hoje")).toBeTruthy();
    expect(screen.getByText("Abrir Implantação").closest("a")?.getAttribute("href")).toBe(
      "/mobipedidos/implantacao",
    );
  });

  it("shows a no-data message on an incomplete payload", () => {
    state.value = { data: {} };
    renderPage();
    expect(screen.getByText("Sem dados do MobiPedidos")).toBeTruthy();
  });

  it("shows the attention block with the pendency counts", () => {
    state.value = { data: overview };
    state.pendencies = { counts: { critical: 2, warning: 1, info: 0 }, items: [] };
    renderPage();
    expect(screen.getByText("Hoje precisa de atenção")).toBeTruthy();
    expect(screen.getByText("2 crítica(s), 1 de atenção e 0 aviso(s).")).toBeTruthy();
    expect(screen.getByText("Ver pendências").closest("a")?.getAttribute("href")).toBe(
      "/mobipedidos/pendencias",
    );
  });

  it("shows no-access message on MP-BACKOFFICE-403", () => {
    state.value = { error: new Error("MP-BACKOFFICE-403") };
    renderPage();
    expect(screen.getByText("Você não tem acesso à gestão do MobiPedidos.")).toBeTruthy();
  });

  it("shows a retry error on other failures", () => {
    state.value = { error: new Error("boom") };
    renderPage();
    expect(screen.getByText("Não foi possível carregar o MobiPedidos")).toBeTruthy();
  });
});
