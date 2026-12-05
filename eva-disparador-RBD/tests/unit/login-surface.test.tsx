import { cleanup, render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import Login from "@/pages/Login";
import { patientLoginPath, resolveLoginSurface } from "@/lib/login-surface";

const state = vi.hoisted(() => ({ surface: "staff" as "staff" | "patient" }));

vi.mock("@/hooks/useAuth", () => ({
  useAuth: () => ({
    user: null,
    loading: false,
    signIn: vi.fn(),
    requestPasswordRecovery: vi.fn(),
    completePasswordRecovery: vi.fn(),
  }),
}));
vi.mock("@/hooks/useTheme", () => ({ useTheme: () => ({ theme: "light", setTheme: vi.fn() }) }));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { functions: { invoke: vi.fn() } },
}));
vi.mock("@/lib/login-surface", async () => {
  const actual = await vi.importActual<typeof import("@/lib/login-surface")>("@/lib/login-surface");
  return { ...actual, currentLoginSurface: () => state.surface };
});

function renderLogin() {
  return render(
    <MemoryRouter initialEntries={["/login"]}>
      <Login />
    </MemoryRouter>,
  );
}

afterEach(() => {
  cleanup();
  state.surface = "staff";
});

describe("resolveLoginSurface", () => {
  it("reserves the patient flow for the exact patient host", () => {
    expect(resolveLoginSurface("app.mobimedical.com.br")).toBe("patient");
    expect(resolveLoginSurface("APP.mobimedical.com.br.")).toBe("patient");
    expect(resolveLoginSurface("crm.yattatecnologia.com")).toBe("staff");
    expect(resolveLoginSurface("127.0.0.1:5173")).toBe("staff");
    expect(resolveLoginSurface("app.mobimedical.com.br:8443")).toBe("staff");
    expect(resolveLoginSurface(null)).toBe("staff");
  });

  it("opens the patient flow on any host when asked with ?acesso=paciente", () => {
    expect(resolveLoginSurface("crm.yattatecnologia.com", "?acesso=paciente")).toBe("patient");
    expect(resolveLoginSurface("127.0.0.1:5173", "?next=%2Fdashboard&acesso=paciente")).toBe(
      "patient",
    );
    expect(resolveLoginSurface("crm.yattatecnologia.com", "?acesso=equipe")).toBe("staff");
    expect(patientLoginPath("?next=%2Fcliente%2Fsaude")).toBe(
      "/login?next=%2Fcliente%2Fsaude&acesso=paciente",
    );
  });
});

describe("Login surface", () => {
  it("shows the EVA management login with e-mail and password first off the patient host", () => {
    renderLogin();

    expect(screen.getByRole("heading", { level: 1, name: "Entrar na EVA" })).toBeInTheDocument();
    expect(screen.getByLabelText("E-mail, CPF ou CNPJ")).toBeInTheDocument();
    expect(screen.getByLabelText("Senha")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Entrar" })).toBeInTheDocument();
    expect(screen.queryByText("Acesse sua saúde")).toBeNull();
    expect(screen.queryByRole("button", { name: /quero me cadastrar/i })).toBeNull();
    expect(screen.queryByRole("button", { name: /informar cpf ou celular/i })).toBeNull();
    expect(screen.queryByRole("button", { name: /já tenho senha/i })).toBeNull();
    expect(screen.queryByText(/Como funciona\?/)).toBeNull();
  });

  it("keeps the MobiMedical patient flow on the patient host", () => {
    state.surface = "patient";
    renderLogin();

    expect(screen.getByRole("heading", { level: 1, name: "Acesse sua saúde" })).toBeInTheDocument();
    expect(screen.getByLabelText("CPF ou celular")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /quero me cadastrar/i })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /já tenho senha/i })).toBeInTheDocument();
    expect(screen.queryByText("Entrar na EVA")).toBeNull();
  });
});
