import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { PatientProfilePanel } from "@/components/patient/PatientAccountPanels";

const authMocks = vi.hoisted(() => ({
  getSession: vi.fn(),
  getUser: vi.fn(),
  setSession: vi.fn(),
  updateUser: vi.fn(),
  createClient: vi.fn(),
}));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { auth: { getSession: authMocks.getSession, getUser: authMocks.getUser } },
}));
vi.mock("@supabase/supabase-js", () => ({ createClient: authMocks.createClient }));

const user = {
  id: "user-1",
  email: "login@example.test",
  phone: "+14155550123",
  user_metadata: { patient_contact_email: "contact@example.test", preserved_field: "kept" },
};

function renderProfile(profileUser = user) {
  return render(
    <PatientProfilePanel
      user={profileUser}
      dark={false}
      onThemeChange={vi.fn()}
      onSignOut={vi.fn()}
      accountError={null}
    />,
  );
}

beforeEach(() => {
  vi.stubEnv("VITE_SUPABASE_URL", "https://supabase.test");
  vi.stubEnv("VITE_SUPABASE_PUBLISHABLE_KEY", "test-publishable-key");
  authMocks.getSession.mockResolvedValue({
    data: { session: { access_token: "access", refresh_token: "refresh" } },
    error: null,
  });
  authMocks.getUser.mockResolvedValue({
    data: {
      user: {
        id: "user-1",
        user_metadata: { patient_contact_email: "contact@example.test" },
      },
    },
    error: null,
  });
  authMocks.setSession.mockResolvedValue({ data: { user: { id: "user-1" } }, error: null });
  authMocks.updateUser.mockResolvedValue({ data: { user: { id: "user-1" } }, error: null });
  authMocks.createClient.mockReturnValue({
    auth: { setSession: authMocks.setSession, updateUser: authMocks.updateUser },
  });
});

afterEach(() => {
  cleanup();
  vi.resetAllMocks();
  vi.unstubAllEnvs();
});

describe("patient account profile controls", () => {
  it("validates matching long passwords before requesting an Auth update", async () => {
    renderProfile();
    fireEvent.click(screen.getByRole("button", { name: "Trocar senha" }));
    fireEvent.change(screen.getByLabelText("Nova senha"), {
      target: { value: "new-password-123" },
    });
    fireEvent.change(screen.getByLabelText("Confirmar nova senha"), {
      target: { value: "different-password" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Salvar nova senha" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("As senhas não coincidem");
    expect(authMocks.updateUser).not.toHaveBeenCalled();
  });

  it("reports password success only after Supabase accepts the update and locks access switching while pending", async () => {
    let finishUpdate!: (result: { error: null; data: { user: { id: string } } }) => void;
    authMocks.updateUser.mockImplementation(
      () =>
        new Promise((resolve) => {
          finishUpdate = resolve;
        }),
    );
    renderProfile();
    fireEvent.click(screen.getByRole("button", { name: "Trocar senha" }));
    fireEvent.change(screen.getByLabelText("Nova senha"), {
      target: { value: "a-secure-new-password" },
    });
    fireEvent.change(screen.getByLabelText("Confirmar nova senha"), {
      target: { value: "a-secure-new-password" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Salvar nova senha" }));
    await waitFor(() =>
      expect(authMocks.updateUser).toHaveBeenCalledWith({ password: "a-secure-new-password" }),
    );
    expect(screen.queryByText("Senha alterada com sucesso.")).not.toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Trocar acesso" })).toBeDisabled();
    finishUpdate({ error: null, data: { user: { id: "user-1" } } });
    expect(await screen.findByRole("status")).toHaveTextContent("Senha alterada com sucesso.");
    expect(screen.queryByLabelText("Nova senha")).not.toBeInTheDocument();
  });

  it("shows reauthentication guidance when Supabase rejects the update for an expired session", async () => {
    authMocks.updateUser.mockResolvedValueOnce({
      error: { status: 401, message: "JWT expired" },
    });
    renderProfile();
    fireEvent.click(screen.getByRole("button", { name: "Trocar senha" }));
    fireEvent.change(screen.getByLabelText("Nova senha"), {
      target: { value: "a-secure-new-password" },
    });
    fireEvent.change(screen.getByLabelText("Confirmar nova senha"), {
      target: { value: "a-secure-new-password" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Salvar nova senha" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("Sua sessão expirou");
  });

  it("saves optional contact email separately from the account login email", async () => {
    renderProfile();
    expect(screen.getByText("E-mail de acesso: login@example.test")).toBeInTheDocument();
    expect(screen.getByText("E-mail de contato: contact@example.test")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Alterar e-mail de contato" }));
    const contact = screen.getByLabelText("E-mail de contato (opcional)");
    fireEvent.change(contact, { target: { value: "new-contact@example.test" } });
    fireEvent.click(screen.getByRole("button", { name: "Salvar e-mail" }));
    expect(await screen.findByRole("status")).toHaveTextContent("não altera seu acesso");
    expect(authMocks.updateUser).toHaveBeenCalledWith({
      data: { patient_contact_email: "new-contact@example.test" },
    });
    expect(authMocks.updateUser.mock.calls[0][0]).not.toHaveProperty("email");
  });

  it("loads a previously saved contact email from the verified current Auth user on profile entry", async () => {
    renderProfile({ id: "user-1", email: "login@example.test", user_metadata: {} });
    expect(await screen.findByText("E-mail de contato: contact@example.test")).toBeInTheDocument();
    expect(authMocks.getUser).toHaveBeenCalledWith("access");
  });

  it("does not let a late contact read overwrite the email being edited", async () => {
    let finishRead!: (result: {
      data: { user: { id: string; user_metadata: { patient_contact_email: string } } };
      error: null;
    }) => void;
    authMocks.getUser.mockImplementationOnce(
      () =>
        new Promise((resolve) => {
          finishRead = resolve;
        }),
    );
    renderProfile({ id: "user-1", email: "login@example.test", user_metadata: {} });
    await waitFor(() => expect(authMocks.getUser).toHaveBeenCalledWith("access"));
    fireEvent.click(screen.getByRole("button", { name: "Cadastrar e-mail de contato" }));
    const input = screen.getByLabelText("E-mail de contato (opcional)");
    fireEvent.change(input, { target: { value: "typed@example.test" } });
    finishRead({
      data: {
        user: { id: "user-1", user_metadata: { patient_contact_email: "stored@example.test" } },
      },
      error: null,
    });
    await waitFor(() => expect(input).toHaveValue("typed@example.test"));
  });

  it("clears password fields when the form is canceled", () => {
    renderProfile();
    fireEvent.click(screen.getByRole("button", { name: "Trocar senha" }));
    fireEvent.change(screen.getByLabelText("Nova senha"), {
      target: { value: "not-stored-password" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Cancelar" }));
    expect(screen.queryByLabelText("Nova senha")).not.toBeInTheDocument();
    expect(authMocks.updateUser).not.toHaveBeenCalled();
  });

  it("clears password fields when the person switches account", () => {
    renderProfile();
    fireEvent.click(screen.getByRole("button", { name: "Trocar senha" }));
    fireEvent.change(screen.getByLabelText("Nova senha"), {
      target: { value: "not-stored-password" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Trocar acesso" }));
    expect(screen.queryByLabelText("Nova senha")).not.toBeInTheDocument();
    expect(screen.queryByLabelText("Confirmar nova senha")).not.toBeInTheDocument();
    expect(authMocks.updateUser).not.toHaveBeenCalled();
  });

  it("does not let a different live Auth account receive the new contact email", async () => {
    authMocks.getUser.mockResolvedValue({
      data: { user: { id: "different-user" } },
      error: null,
    });
    renderProfile();
    fireEvent.click(screen.getByRole("button", { name: "Alterar e-mail de contato" }));
    fireEvent.change(screen.getByLabelText("E-mail de contato (opcional)"), {
      target: { value: "new-contact@example.test" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Salvar e-mail" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("não corresponde a esta conta");
    expect(authMocks.updateUser).not.toHaveBeenCalled();
  });
});
