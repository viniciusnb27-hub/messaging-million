import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import PatientsTab from "@/components/eva/clinica-gestao/PatientsTab";

class ResizeObserverStub {
  observe() {}
  unobserve() {}
  disconnect() {}
}
vi.stubGlobal("ResizeObserver", ResizeObserverStub);

const mocks = vi.hoisted(() => ({ patients: vi.fn() }));

vi.mock("@/lib/eva/rpc", () => ({
  createRpcCaller: () => (_name: string, args?: unknown) => mocks.patients(args),
}));
vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({ data: { empresaId: "emp1" }, isLoading: false }),
}));

function patient(overrides: Record<string, unknown> = {}) {
  return {
    client_id: "c1",
    name: "Maria Souza",
    cpf_masked: "***.***.123-45",
    status: "PAGANTE",
    plan_label: null,
    role: "TITULAR",
    holder_client_id: null,
    dependents_count: 2,
    lsx_linked: true,
    last_consultation_at: null,
    paid_until: "2026-12-10T12:00:00Z",
    ...overrides,
  };
}

function page(items: unknown[]) {
  return {
    generated_at: "2026-11-04T12:00:00Z",
    total: items.length,
    counts: { PAGANTE: 3, INADIMPLENTE: 1 },
    items,
  };
}

function mount() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter>
        <PatientsTab />
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

beforeEach(() => vi.clearAllMocks());
afterEach(cleanup);

describe("PatientsTab", () => {
  it("lista pacientes, null como sem dado e link para a ficha", async () => {
    mocks.patients.mockResolvedValue(page([patient()]));
    mount();
    expect((await screen.findAllByText("Maria Souza")).length).toBeGreaterThan(0);
    expect(screen.getAllByText("***.***.123-45").length).toBeGreaterThan(0);
    expect(screen.getAllByText("sem dado").length).toBeGreaterThan(0);
    expect(screen.getAllByText("Titular").length).toBeGreaterThan(0);
    const link = screen.getAllByRole("link", { name: "Maria Souza" })[0];
    expect(link.getAttribute("href")).toBe("/crm/clientes/c1");
    expect(screen.getByLabelText("Pacientes por status")).toBeTruthy();
    expect(mocks.patients).toHaveBeenCalledWith({
      p_empresa: "emp1",
      p_search: null,
      p_status: null,
      p_limit: 50,
      p_offset: 0,
    });
  });

  it("busca com debounce", async () => {
    mocks.patients.mockResolvedValue(page([patient()]));
    mount();
    await screen.findAllByText("Maria Souza");
    fireEvent.change(screen.getByLabelText("Buscar paciente"), { target: { value: "mar" } });
    expect(mocks.patients).toHaveBeenCalledTimes(1);
    await waitFor(() =>
      expect(mocks.patients).toHaveBeenLastCalledWith(expect.objectContaining({ p_search: "mar" })),
    );
  });

  it("mostra vazio, sem acesso e erro com nova tentativa", async () => {
    mocks.patients.mockResolvedValueOnce(page([]));
    mount();
    expect(await screen.findByText("Nenhum paciente encontrado")).toBeTruthy();
    cleanup();
    mocks.patients.mockRejectedValueOnce(new Error("CLINIC-BACKOFFICE-403"));
    mount();
    expect(await screen.findByText("Você não tem acesso à gestão da Clínica.")).toBeTruthy();
    cleanup();
    mocks.patients.mockRejectedValueOnce(new Error("boom"));
    mount();
    const retry = await screen.findByRole("button", { name: /Tentar novamente/ });
    mocks.patients.mockResolvedValueOnce(page([patient()]));
    await act(async () => fireEvent.click(retry));
    expect((await screen.findAllByText("Maria Souza")).length).toBeGreaterThan(0);
  });
});
