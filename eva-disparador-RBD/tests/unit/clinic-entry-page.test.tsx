import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import type { ReactNode } from "react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import ClinicEntryPage from "@/pages/ClinicEntryPage";

const { invoke, requestFirstAccess } = vi.hoisted(() => ({
  invoke: vi.fn(),
  requestFirstAccess: vi.fn(),
}));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { functions: { invoke } } }));
vi.mock("@/hooks/useAuth", () => ({ useAuth: () => ({ requestFirstAccess }) }));
vi.mock("@/components/eva", () => ({
  BrandMark: () => <span>EVA</span>,
  GlassCard: ({ children }: { children: ReactNode }) => <div>{children}</div>,
  StatusBadge: ({ children }: { children: ReactNode }) => <span>{children}</span>,
}));

const challenge = "12345678-1234-1234-1234-1234567890ab.abcDEF_123-xyz7890abcDEF_123-xyz7890abcDEF";
// Shape-only fixture: the Edge verifier is mocked; this is not an HMAC signature.
const handoffToken = `87654321-4321-4321-4321-ba0987654321.${"a".repeat(43)}`;

function renderEntry(path = `/entrada-clinica?challenge=${challenge}`) {
  return render(
    <MemoryRouter initialEntries={[path]}>
      <ClinicEntryPage />
    </MemoryRouter>,
  );
}

async function submitCpf() {
  fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "123.456.789-01" } });
  fireEvent.click(screen.getByRole("button", { name: /entrar na clínica/i }));
  await waitFor(() => expect(invoke).toHaveBeenCalledTimes(1));
}

afterEach(() => {
  cleanup();
  invoke.mockReset();
  requestFirstAccess.mockReset();
  window.history.replaceState({}, "", "/");
  window.localStorage.clear();
  window.sessionStorage.clear();
});

describe("WhatsApp clinic entry page", () => {
  it("does not expose a clinical entry form without a temporary handoff", () => {
    renderEntry("/entrada-clinica");
    expect(screen.getByRole("alert")).toHaveTextContent(/não é válido ou expirou/i);
    expect(screen.queryByLabelText("CPF")).not.toBeInTheDocument();
    expect(screen.queryByLabelText(/e-mail/i)).not.toBeInTheDocument();
    expect(screen.queryByLabelText(/senha/i)).not.toBeInTheDocument();
    expect(invoke).not.toHaveBeenCalled();
  });

  it("moves from the handoff to the OTP form without exposing the token in browser storage or URL", async () => {
    invoke.mockResolvedValue({ error: null, data: { accepted: true, handoffToken } });
    renderEntry();
    await submitCpf();
    expect(invoke).toHaveBeenCalledWith("eva-patient-clinic-handoff", {
      body: { action: "confirm_identity", challenge, cpf: "12345678901" },
    });
    expect(screen.getByLabelText("Código recebido no WhatsApp")).toBeInTheDocument();
    expect(screen.getByLabelText("CPF")).toHaveValue("12345678901");
    expect(window.location.search).not.toContain(handoffToken);
    expect(window.sessionStorage.getItem("eva.clinic-handoff-token")).toBeNull();
    expect(window.localStorage.length).toBe(0);
    expect(screen.queryByRole("button", { name: /ver como funciona/i })).not.toBeInTheDocument();
    expect(screen.queryByLabelText(/e-mail/i)).not.toBeInTheDocument();
  });

  it("rejects an opaque or malformed handoff response without transitioning", async () => {
    invoke.mockResolvedValue({
      error: null,
      data: { accepted: true, handoffToken: "opaque-token" },
    });
    renderEntry();
    await submitCpf();
    expect(screen.getByRole("status")).toHaveTextContent(/não foi possível confirmar/i);
    expect(screen.queryByLabelText("Código recebido no WhatsApp")).not.toBeInTheDocument();
  });

  it("keeps a neutral failure out of the first-access success state", async () => {
    invoke.mockResolvedValue({ error: new Error("unavailable"), data: null });
    renderEntry();
    await submitCpf();
    expect(screen.getByRole("status")).toHaveTextContent(/não foi possível confirmar/i);
    expect(screen.queryByText(/primeiro acesso concluído/i)).not.toBeInTheDocument();
  });

  it("requires completed=true and offers login only after successful OTP completion", async () => {
    invoke.mockResolvedValue({ error: null, data: { accepted: true, handoffToken } });
    requestFirstAccess.mockResolvedValue({ error: null, completed: false });
    renderEntry();
    await submitCpf();
    fireEvent.change(screen.getByLabelText("Código recebido no WhatsApp"), {
      target: { value: "123456" },
    });
    fireEvent.change(screen.getByLabelText(/nova senha/i), {
      target: { value: "senha-segura-com-12" },
    });
    fireEvent.click(screen.getByRole("button", { name: /continuar com segurança/i }));
    await waitFor(() => expect(requestFirstAccess).toHaveBeenCalledTimes(1));
    expect(screen.getByRole("status")).toHaveTextContent(/não foi possível concluir/i);
    expect(screen.queryByRole("link", { name: /ir para o login/i })).not.toBeInTheDocument();
    requestFirstAccess.mockResolvedValue({ error: null, completed: true });
    fireEvent.click(screen.getByRole("button", { name: /continuar com segurança/i }));
    await waitFor(() =>
      expect(screen.getByRole("link", { name: /ir para o login/i })).toBeInTheDocument(),
    );
    expect(screen.getByRole("status")).toHaveTextContent(/primeiro acesso concluído/i);
  });
});
