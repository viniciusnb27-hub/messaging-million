import { cleanup, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import AdminUsersPage from "@/pages/AdminUsersPage";
import { getAcademyLoadError } from "@/pages/v11/AcademyNativeV11Page";

const state = vi.hoisted(() => ({
  runtime: { isLoading: false, data: null as unknown },
  invoke: vi.fn(),
}));

vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => state.runtime,
}));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { functions: { invoke: state.invoke } },
}));
vi.mock("sonner", () => ({ toast: { error: vi.fn(), success: vi.fn() } }));

function setRuntime(roles: string[], capabilities: string[]) {
  state.runtime = {
    isLoading: false,
    data: { empresaId: "empresa-1", userId: "u1", roles, capabilities },
  };
}

describe("F47 PF - Gestão de usuários", () => {
  beforeEach(() => {
    state.invoke.mockReset();
    state.invoke.mockResolvedValue({ data: { users: [] }, error: null });
  });
  afterEach(() => cleanup());

  it("vendedor sem org.manage vê aviso de acesso e não dispara a listagem", async () => {
    setRuntime(["seller"], ["sales.workspace.read"]);
    render(<AdminUsersPage />);
    expect(screen.getByTestId("admin-users-denied")).toBeTruthy();
    expect(screen.queryByText("Adicionar usuário")).toBeNull();
    await Promise.resolve();
    expect(state.invoke).not.toHaveBeenCalled();
  });

  it("quem tem org.manage lista os usuários da empresa", async () => {
    setRuntime(["c_level"], ["org.manage"]);
    render(<AdminUsersPage />);
    await waitFor(() => expect(state.invoke).toHaveBeenCalledTimes(1));
    expect(state.invoke.mock.calls[0]?.[1]).toMatchObject({
      body: { action: "list", empresaId: "empresa-1" },
    });
    expect(screen.queryByTestId("admin-users-denied")).toBeNull();
  });

  it("Super Admin lista mesmo sem a capability explícita", async () => {
    setRuntime(["admin"], []);
    render(<AdminUsersPage />);
    await waitFor(() => expect(state.invoke).toHaveBeenCalledTimes(1));
  });
});

describe("F47 PF - Academy erro de carga", () => {
  it("não mostra mensagem técnica em inglês ao aprendiz", () => {
    const result = getAcademyLoadError(new Error("PGRST301 jwt expired"));
    expect(result.description).not.toContain("PGRST301");
    expect(result.description).toContain("Tente novamente");
  });

  it("acesso negado vira orientação sobre o vínculo", () => {
    const result = getAcademyLoadError(new Error("Academy access denied"));
    expect(result.title).toContain("indisponível");
  });
});
