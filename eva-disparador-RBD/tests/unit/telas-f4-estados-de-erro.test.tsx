import { cleanup, render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import AgentFactoryV11Page from "@/pages/v11/AgentFactoryV11Page";
import ClinicAdminWorkspaceV11Page from "@/pages/v11/ClinicAdminWorkspaceV11Page";

const mocks = vi.hoisted(() => ({
  factory: { isError: false, isLoading: false, error: null as unknown, data: [] as unknown[] },
  clinicError: null as unknown,
}));

vi.mock("@/components/clinic/ClinicaGestaoResumo", () => ({ ClinicaGestaoResumo: () => null }));
vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({ data: { empresaId: "empresa-1", capabilities: [], roles: [] } }),
}));
vi.mock("@/lib/eva/automation-governance", () => ({
  useEvaAgentFactory: () => ({
    query: mocks.factory,
    createVersion: { isPending: false, mutate: vi.fn() },
    transition: { isPending: false, mutate: vi.fn() },
  }),
}));
vi.mock("@/lib/eva/clinic-admin", () => ({
  useClinicAdmin: () => ({
    readiness: { isFetching: false, isError: false, data: null, refetch: vi.fn() },
    onboarding: { isFetching: false, isError: false, data: null, refetch: vi.fn() },
    query: { error: mocks.clinicError, data: undefined },
    configureProvider: { isPending: false, mutate: vi.fn() },
    upsertRelationship: { isPending: false, mutate: vi.fn() },
    upsertEntitlement: { isPending: false, mutate: vi.fn() },
  }),
}));

afterEach(() => {
  cleanup();
  mocks.factory = { isError: false, isLoading: false, error: null, data: [] };
  mocks.clinicError = null;
});

describe("telas F4: erros em português e estado vazio", () => {
  it("Agentes: mostra aviso em português quando a leitura falha, sem inglês técnico", () => {
    mocks.factory = {
      isError: true,
      isLoading: false,
      error: new Error("Agent Factory access denied"),
      data: [],
    };
    render(
      <MemoryRouter>
        <AgentFactoryV11Page />
      </MemoryRouter>,
    );
    const alert = screen.getByRole("alert");
    expect(alert).toHaveTextContent("Não foi possível carregar os agentes");
    expect(alert).not.toHaveTextContent("access denied");
  });

  it("Agentes: lista vazia explica o que fazer em vez de ficar em branco", () => {
    render(
      <MemoryRouter>
        <AgentFactoryV11Page />
      </MemoryRouter>,
    );
    expect(screen.getByText(/Nenhum agente registrado ainda/)).toBeInTheDocument();
  });

  it("Clínica: erro em inglês do banco não chega à tela", () => {
    mocks.clinicError = new Error("Clinic admin access denied");
    render(<ClinicAdminWorkspaceV11Page />, { wrapper: MemoryRouter });
    expect(screen.getByText(/Não foi possível carregar a clínica/)).toBeInTheDocument();
    expect(screen.queryByText(/access denied/)).not.toBeInTheDocument();
  });
});
