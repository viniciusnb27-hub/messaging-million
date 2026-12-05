import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import PendenciesTab from "@/components/eva/clinica-gestao/PendenciesTab";

class ResizeObserverStub {
  observe() {}
  unobserve() {}
  disconnect() {}
}
vi.stubGlobal("ResizeObserver", ResizeObserverStub);

const mocks = vi.hoisted(() => ({ pendencies: vi.fn() }));

vi.mock("@/lib/eva/rpc", () => ({
  createRpcCaller: () => (name: string, args?: unknown) => {
    if (name === "eva_clinic_backoffice_pendencies") return mocks.pendencies(args);
    throw new Error(`rpc inesperada: ${name}`);
  },
}));
vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({ data: { empresaId: "empresa-1" }, isLoading: false }),
}));

function item(overrides: Record<string, unknown> = {}) {
  return {
    id: "p1",
    code: "clinic_session_reconcile_required",
    title: "Sessão paga sem conciliação",
    severity: "critical",
    client_id: "c1",
    client_label: "Maria Souza",
    amount_cents: 12990,
    opened_at: "2026-11-03T10:00:00Z",
    age_hours: 30,
    action_href: "/financeiro",
    ...overrides,
  };
}

function data(items: unknown[]) {
  return {
    generated_at: "2026-11-04T12:00:00Z",
    total: items.length,
    by_severity: { critical: 1, high: 1, medium: 0 },
    items,
  };
}

function mount() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter>
        <PendenciesTab />
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

beforeEach(() => vi.clearAllMocks());
afterEach(cleanup);

describe("aba Pendências da Clínica", () => {
  it("mostra título, cliente, valor, idade e Resolver sem código técnico", async () => {
    mocks.pendencies.mockResolvedValue(
      data([
        item(),
        item({ id: "p2", severity: "high", title: "Reembolso a conferir", action_href: null }),
      ]),
    );
    mount();
    expect(await screen.findByText("Sessão paga sem conciliação")).toBeTruthy();
    expect(screen.getAllByText("Maria Souza").length).toBeGreaterThan(0);
    expect(screen.getAllByText(/R\$\s?129,90/).length).toBeGreaterThan(0);
    expect(screen.getAllByText("1 dia").length).toBeGreaterThan(0);
    expect(screen.getAllByRole("link", { name: "Resolver" })).toHaveLength(1);
    expect(screen.queryByText(/clinic_session/)).toBeNull();
    expect(screen.queryByText("p1")).toBeNull();
    expect(mocks.pendencies).toHaveBeenCalledWith({ p_empresa: "empresa-1" });
  });

  it("filtra por gravidade", async () => {
    mocks.pendencies.mockResolvedValue(
      data([item(), item({ id: "p2", severity: "high", title: "Reembolso a conferir" })]),
    );
    mount();
    await screen.findByText("Reembolso a conferir");
    fireEvent.click(screen.getByRole("button", { name: "Altas" }));
    expect(screen.queryByText("Sessão paga sem conciliação")).toBeNull();
    expect(screen.getByText("Reembolso a conferir")).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Médias" }));
    expect(screen.getByText("Nenhuma pendência")).toBeTruthy();
  });

  it("lista vazia mostra Nenhuma pendência", async () => {
    mocks.pendencies.mockResolvedValue(data([]));
    mount();
    expect(await screen.findByText("Nenhuma pendência")).toBeTruthy();
  });

  it("erro mostra Tentar novamente e refaz a chamada", async () => {
    mocks.pendencies.mockRejectedValueOnce(new Error("falha"));
    mocks.pendencies.mockResolvedValueOnce(data([]));
    mount();
    fireEvent.click(await screen.findByRole("button", { name: "Tentar novamente" }));
    expect(await screen.findByText("Nenhuma pendência")).toBeTruthy();
    expect(mocks.pendencies).toHaveBeenCalledTimes(2);
  });

  it("sem acesso mostra o aviso da Diretoria", async () => {
    mocks.pendencies.mockRejectedValue(new Error("CLINIC-BACKOFFICE-403"));
    mount();
    expect(await screen.findByText("Você não tem acesso à gestão da Clínica.")).toBeTruthy();
  });
});
