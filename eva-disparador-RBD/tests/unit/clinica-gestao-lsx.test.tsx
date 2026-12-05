import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import LsxTab from "@/components/eva/clinica-gestao/LsxTab";
import type { ClinicLsxHealth } from "@/lib/eva/clinic-backoffice";

const mocks = vi.hoisted(() => ({
  health: vi.fn(),
  refetch: vi.fn(),
}));

vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({ data: { empresaId: "empresa-1" }, isLoading: false }),
}));

vi.mock("@/lib/eva/clinic-backoffice", async (importOriginal) => {
  const original = await importOriginal<typeof import("@/lib/eva/clinic-backoffice")>();
  return { ...original, useClinicLsxHealth: () => mocks.health() };
});

function health(overrides: Partial<ClinicLsxHealth> = {}): ClinicLsxHealth {
  return {
    generated_at: "2026-11-04T15:00:00Z",
    import: {
      last_run_at: "2026-11-04T14:00:00Z",
      status: "ok",
      imported: 120,
      pending: 0,
      failed: 0,
    },
    profile_mirror: { pending: 2, failed: 0 },
    cadastro: { pending: 0, failed: 3 },
    courtesy: { pending: 0, failed: 0 },
    financial_syncs: { unknown: 4, oldest_unknown_at: "2026-11-03T10:00:00Z" },
    duplicates: 1,
    last_webhook_at: "2026-11-04T14:30:00Z",
    ...overrides,
  };
}

function mount() {
  return render(
    <MemoryRouter>
      <LsxTab />
    </MemoryRouter>,
  );
}

beforeEach(() => vi.clearAllMocks());
afterEach(cleanup);

describe("LsxTab", () => {
  it("mostra carregando", () => {
    mocks.health.mockReturnValue({ isLoading: true, isError: false, data: undefined });
    mount();
    expect(screen.getByRole("status", { name: /Carregando a saúde da LSX/ })).toBeTruthy();
  });

  it("mostra os blocos e o atalho de conferência", () => {
    mocks.health.mockReturnValue({ isLoading: false, isError: false, data: health() });
    mount();
    expect(screen.getByText("Importação")).toBeTruthy();
    expect(screen.getByText("Espelho do perfil")).toBeTruthy();
    expect(screen.getByText("Sincronizações sem resposta")).toBeTruthy();
    expect(screen.getByText("Último retorno da LSX")).toBeTruthy();
    expect(screen.getByText("Crítico")).toBeTruthy();
    expect(screen.getByText("120")).toBeTruthy();
    // O link para /crm/mobimedical-auth-reconcile foi removido: a rota é um placeholder oculto.
    expect(screen.queryByRole("link", { name: /Conferir contas dos pacientes/ })).toBeNull();
  });

  it("campo null vira sem dado", () => {
    mocks.health.mockReturnValue({
      isLoading: false,
      isError: false,
      data: health({
        import: null,
        profile_mirror: null,
        cadastro: null,
        courtesy: null,
        financial_syncs: null,
        duplicates: null,
        last_webhook_at: null,
      }),
    });
    mount();
    expect(screen.getAllByText("sem dado").length).toBeGreaterThanOrEqual(10);
    expect(screen.queryByText("Crítico")).toBeNull();
  });

  it("erro oferece Tentar novamente", () => {
    mocks.health.mockReturnValue({
      isLoading: false,
      isError: true,
      error: new Error("falhou"),
      refetch: mocks.refetch,
    });
    mount();
    fireEvent.click(screen.getByRole("button", { name: /Tentar novamente/ }));
    expect(mocks.refetch).toHaveBeenCalledTimes(1);
  });

  it("sem acesso mostra aviso da Clínica", () => {
    mocks.health.mockReturnValue({
      isLoading: false,
      isError: true,
      error: new Error("CLINIC-BACKOFFICE-403"),
      refetch: mocks.refetch,
    });
    mount();
    expect(screen.getByText("Você não tem acesso à gestão da Clínica.")).toBeTruthy();
    expect(screen.queryByRole("button", { name: /Tentar novamente/ })).toBeNull();
  });
});
