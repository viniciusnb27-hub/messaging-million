import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import Login from "@/pages/Login";

const mocks = vi.hoisted(() => ({
  invoke: vi.fn(),
  signIn: vi.fn(),
  requestPasswordRecovery: vi.fn(),
  completePasswordRecovery: vi.fn(),
}));

vi.mock("@/hooks/useAuth", () => ({
  useAuth: () => ({
    user: null,
    loading: false,
    signIn: mocks.signIn,
    requestPasswordRecovery: mocks.requestPasswordRecovery,
    completePasswordRecovery: mocks.completePasswordRecovery,
  }),
}));
vi.mock("@/hooks/useTheme", () => ({ useTheme: () => ({ theme: "light", setTheme: vi.fn() }) }));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { functions: { invoke: mocks.invoke } },
}));
// Self-registration only exists on the patient host surface.
vi.mock("@/lib/login-surface", () => ({ currentLoginSurface: () => "patient" }));

const TEST_PASSWORD = ["senha", "de", "teste", "123"].join("-");

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

describe("patient self-registration entry", () => {
  it("keeps registration in the portal, verifies the phone and signs in after completion", async () => {
    const user = userEvent.setup();
    mocks.invoke
      .mockResolvedValueOnce({ data: { challenge: "opaque-challenge" }, error: null })
      .mockResolvedValueOnce({ data: { completed: true }, error: null });
    mocks.signIn.mockResolvedValue({ error: null });

    render(
      <MemoryRouter initialEntries={["/login"]}>
        <Login />
      </MemoryRouter>,
    );
    await user.click(screen.getByRole("button", { name: /quero me cadastrar/i }));

    expect(
      screen.getByRole("heading", { name: "Crie seu acesso MobiMedical" }),
    ).toBeInTheDocument();
    expect(screen.queryByRole("link", { name: /whatsapp|conversar/i })).not.toBeInTheDocument();
    fireEvent.change(screen.getByLabelText("Nome completo"), {
      target: { value: "Maria da Silva" },
    });
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
    fireEvent.change(screen.getByLabelText("Celular com DDD"), {
      target: { value: "41999998888" },
    });
    await user.click(screen.getByRole("checkbox"));
    await user.click(screen.getByRole("button", { name: "Continuar" }));

    expect(await screen.findByLabelText("Código de 6 dígitos")).toBeInTheDocument();
    expect(mocks.invoke).toHaveBeenNthCalledWith(
      1,
      "eva-patient-self-registration-start",
      expect.objectContaining({
        body: expect.objectContaining({
          fullName: "Maria da Silva",
          cpf: "52998224725",
          phone: "41999998888",
          consentVersion: "portal-patient-registration-v2",
        }),
      }),
    );
    expect(screen.getByText(/sem sair do portal/)).toBeInTheDocument();

    fireEvent.change(await screen.findByPlaceholderText("Digite o código"), {
      target: { value: "123456" },
    });
    fireEvent.change(screen.getByLabelText("Crie uma senha"), {
      target: { value: TEST_PASSWORD },
    });
    fireEvent.change(screen.getByLabelText("Digite a senha novamente"), {
      target: { value: TEST_PASSWORD },
    });
    await user.click(screen.getByRole("button", { name: "Criar meu acesso" }));

    expect(mocks.invoke).toHaveBeenNthCalledWith(
      2,
      "eva-patient-self-registration-complete",
      expect.objectContaining({
        body: expect.objectContaining({
          challenge: "opaque-challenge",
          fullName: "Maria da Silva",
          cpf: "52998224725",
          phone: "41999998888",
          consentVersion: "portal-patient-registration-v2",
          otp: "123456",
          password: TEST_PASSWORD,
        }),
      }),
    );
    expect(mocks.signIn).toHaveBeenCalledWith("41999998888", TEST_PASSWORD);
  });
});
