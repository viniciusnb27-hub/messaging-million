import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import ConsultationsTab from "@/components/eva/clinica-gestao/ConsultationsTab";

class ResizeObserverStub {
  observe() {}
  unobserve() {}
  disconnect() {}
}
vi.stubGlobal("ResizeObserver", ResizeObserverStub);

const mocks = vi.hoisted(() => ({ hook: vi.fn() }));

vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({ data: { empresaId: "emp-1" }, isLoading: false }),
}));
vi.mock("@/lib/eva/clinic-backoffice", async () => {
  const actual = await vi.importActual<typeof import("@/lib/eva/clinic-backoffice")>(
    "@/lib/eva/clinic-backoffice",
  );
  return { ...actual, useClinicConsultations: mocks.hook };
});

const payload = {
  generated_at: "2026-11-04T12:00:00Z",
  total: 2,
  summary: { requested: 9, confirmed: 5, cancelled: 2, unknown: 1, failed: 3 },
  items: [
    {
      id: "k1",
      kind: "PA",
      specialty: "Clínico geral",
      client_id: "c1",
      client_label: "Maria Souza",
      scheduled_for: null,
      status: "confirmed",
      created_at: "2026-11-03T15:00:00Z",
    },
    {
      id: "k2",
      kind: "SESSAO",
      specialty: null,
      client_id: null,
      client_label: null,
      scheduled_for: "2026-11-05T13:00:00Z",
      status: "unknown",
      created_at: "2026-11-03T15:00:00Z",
    },
  ],
};

function ok(data: unknown = payload) {
  return { data, isLoading: false, isError: false, error: null, refetch: vi.fn() };
}

function mount() {
  return render(
    <MemoryRouter>
      <ConsultationsTab />
    </MemoryRouter>,
  );
}

beforeEach(() => vi.clearAllMocks());
afterEach(cleanup);

describe("Clínica: Consultas", () => {
  it("mostra faixa, lista e link da ficha, sem UUID", () => {
    mocks.hook.mockReturnValue(ok());
    const { container } = mount();
    expect(screen.getAllByText("Pedidas").length).toBeGreaterThan(0);
    expect(screen.getAllByText("9").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Pronto atendimento").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Sessão").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Sem resposta da clínica").length).toBeGreaterThan(0);
    const link = screen.getAllByRole("link", { name: "Maria Souza" })[0];
    expect(link.getAttribute("href")).toBe("/crm/clientes/c1");
    expect(container.textContent).not.toContain("k1");
    expect(container.textContent).not.toContain("emp-1");
  });

  it("filtros chamam o hook com status e período", () => {
    mocks.hook.mockReturnValue(ok());
    mount();
    fireEvent.change(screen.getByLabelText("Período"), { target: { value: "90" } });
    fireEvent.change(screen.getByLabelText("Situação"), { target: { value: "confirmed" } });
    expect(mocks.hook).toHaveBeenLastCalledWith("emp-1", {
      status: "confirmed",
      days: 90,
      limit: 50,
      offset: 0,
    });
  });

  it("vazio, carregando, erro e sem acesso", () => {
    mocks.hook.mockReturnValue(ok({ ...payload, total: 0, items: [] }));
    mount();
    expect(screen.getByText("Nenhuma consulta no período")).toBeTruthy();
    cleanup();

    mocks.hook.mockReturnValue({ ...ok(null), data: undefined, isLoading: true });
    mount();
    expect(screen.getByRole("status", { name: "Carregando consultas" })).toBeTruthy();
    cleanup();

    const refetch = vi.fn();
    mocks.hook.mockReturnValue({
      data: undefined,
      isLoading: false,
      isError: true,
      error: new Error("falhou"),
      refetch,
    });
    mount();
    fireEvent.click(screen.getByRole("button", { name: /Tentar novamente/ }));
    expect(refetch).toHaveBeenCalled();
    cleanup();

    mocks.hook.mockReturnValue({
      data: undefined,
      isLoading: false,
      isError: true,
      error: new Error("CLINIC-BACKOFFICE-403"),
      refetch,
    });
    mount();
    expect(screen.getByText("Você não tem acesso à gestão da Clínica.")).toBeTruthy();
  });
});
