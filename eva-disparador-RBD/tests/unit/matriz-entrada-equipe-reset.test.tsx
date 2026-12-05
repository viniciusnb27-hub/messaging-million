// Matriz de entrada, Eva (equipe): a tela do link de recuperação de senha. IDs [EQP-3x].
// O link do e-mail abre /reset-password já com a sessão de recuperação. O app (carregado antes
// desta tela, que é sob demanda) consome o link e o evento PASSWORD_RECOVERY passa antes de a tela
// existir: sem olhar a sessão, o formulário ficava travado com o link válido.
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const auth = vi.hoisted(() => ({
  session: null as null | { access_token: string },
  eventos: [] as Array<(evento: string, sessao: unknown) => void>,
  updateUser: vi.fn(async () => ({ error: null })),
}));

vi.mock("@/integrations/supabase/client", () => ({
  supabase: {
    auth: {
      onAuthStateChange: (callback: (evento: string, sessao: unknown) => void) => {
        auth.eventos.push(callback);
        return { data: { subscription: { unsubscribe: vi.fn() } } };
      },
      getSession: async () => ({ data: { session: auth.session } }),
      updateUser: auth.updateUser,
    },
  },
}));
vi.mock("sonner", () => ({ toast: { error: vi.fn(), success: vi.fn() } }));

import ResetPassword from "@/pages/ResetPassword";

const abrir = () =>
  render(
    <MemoryRouter initialEntries={["/reset-password"]}>
      <ResetPassword />
    </MemoryRouter>,
  );

beforeEach(() => {
  auth.session = null;
  auth.eventos = [];
  auth.updateUser.mockClear();
});
afterEach(cleanup);

describe("[EQP-3x] Tela do link de recuperação de senha", () => {
  it("[EQP-33] sem link e sem sessão, nada é liberado e a tela diz o que fazer", async () => {
    abrir();
    expect(await screen.findByRole("alert")).toHaveTextContent(
      "Abra o link seguro recebido no seu e-mail",
    );
    expect(screen.getByRole("button", { name: "Atualizar senha" })).toBeDisabled();
  });

  it("[EQP-34] link já consumido pelo app antes da tela abrir: a sessão dele libera o formulário", async () => {
    auth.session = { access_token: "sessao-do-link" };
    abrir();
    await waitFor(() =>
      expect(screen.getByRole("button", { name: "Atualizar senha" })).toBeEnabled(),
    );
    expect(screen.queryByRole("alert")).toBeNull();
    fireEvent.change(screen.getByLabelText("Nova senha"), {
      target: { value: "nova-senha-de-teste-1" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Atualizar senha" }));
    await waitFor(() =>
      expect(auth.updateUser).toHaveBeenCalledWith({ password: "nova-senha-de-teste-1" }),
    );
  });

  it("[EQP-35] evento PASSWORD_RECOVERY ao vivo também libera o formulário", async () => {
    abrir();
    await waitFor(() => expect(auth.eventos).toHaveLength(1));
    expect(screen.getByRole("button", { name: "Atualizar senha" })).toBeDisabled();
    auth.eventos[0]("PASSWORD_RECOVERY", { access_token: "x" });
    await waitFor(() =>
      expect(screen.getByRole("button", { name: "Atualizar senha" })).toBeEnabled(),
    );
  });

  it("[EQP-36] evento de login comum sem link de convite não libera a troca de senha", async () => {
    abrir();
    await waitFor(() => expect(auth.eventos).toHaveLength(1));
    auth.eventos[0]("SIGNED_IN", { access_token: "x" });
    auth.eventos[0]("INITIAL_SESSION", null);
    expect(screen.getByRole("button", { name: "Atualizar senha" })).toBeDisabled();
  });
});
