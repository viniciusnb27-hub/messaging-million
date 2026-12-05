import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { PatientPrincipalSelfBindingCard } from "@/components/clinic/PatientPrincipalSelfBindingCard";

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc: mocks.rpc } }));

const preview = {
  available: true,
  maskedPhoneSuffix: "***6789",
  reviewedExpiredRegistrationCount: 2,
  fingerprint: "a".repeat(64),
  externalEffects: false,
};

beforeEach(() => mocks.rpc.mockReset());
afterEach(cleanup);

describe("PatientPrincipalSelfBindingCard", () => {
  it("previews without raw identifiers, requires both explicit approvals, and accepts PENDING only", async () => {
    mocks.rpc
      .mockResolvedValueOnce({ data: preview, error: null })
      .mockResolvedValueOnce({ data: { status: "PENDING", externalEffects: false }, error: null });
    render(<PatientPrincipalSelfBindingCard empresaId="empresa-1" />);

    fireEvent.click(screen.getByRole("button", { name: "Revisar minha associação" }));
    expect(await screen.findByText("***6789")).toBeInTheDocument();
    expect(mocks.rpc).toHaveBeenCalledWith("eva_patient_principal_self_preview", {
      p_empresa: "empresa-1",
    });

    const confirm = screen.getByRole("button", { name: "Solicitar vínculo pendente" });
    expect(confirm).toBeDisabled();
    fireEvent.click(screen.getAllByRole("checkbox")[0]);
    fireEvent.change(screen.getByLabelText("Motivo da revisão"), {
      target: { value: "Revisar minha identidade própria" },
    });
    fireEvent.change(screen.getByLabelText("Motivo da minha aprovação explícita"), {
      target: { value: "Autorizo o vínculo em meu nome" },
    });
    fireEvent.click(screen.getAllByRole("checkbox")[1]);
    expect(confirm).toBeEnabled();
    fireEvent.click(confirm);

    await screen.findByText(/Solicitação pendente criada/);
    expect(mocks.rpc).toHaveBeenCalledTimes(2);
    expect(mocks.rpc.mock.calls[1][0]).toBe("eva_patient_principal_self_confirm");
    expect(mocks.rpc.mock.calls[1][1]).toEqual(
      expect.objectContaining({
        p_empresa: "empresa-1",
        p_expected_fingerprint: "a".repeat(64),
        p_same_person_confirmed: true,
        p_reason: "Revisar minha identidade própria",
        p_self_approval_reason: "Autorizo o vínculo em meu nome",
        p_idempotency_key: expect.stringMatching(/^[0-9a-f-]{36}$/i),
      }),
    );
    expect(JSON.stringify(mocks.rpc.mock.calls)).not.toMatch(
      /cpf|canonical_id|patient_id|client_id/i,
    );
    expect(screen.getByText(/nenhum OTP foi enviado/i)).toBeInTheDocument();
  });

  it("shows a safe unavailable state when no own candidate exists", async () => {
    mocks.rpc.mockResolvedValue({
      data: { available: false, externalEffects: false },
      error: null,
    });
    render(<PatientPrincipalSelfBindingCard empresaId="empresa-1" />);
    fireEvent.click(screen.getByRole("button", { name: "Revisar minha associação" }));
    expect(await screen.findByRole("alert")).toHaveTextContent(
      "Não há uma associação própria disponível",
    );
    expect(screen.queryByLabelText("Detalhes da revisão própria")).not.toBeInTheDocument();
  });

  it("does not report completion when confirm returns anything other than PENDING", async () => {
    mocks.rpc
      .mockResolvedValueOnce({ data: preview, error: null })
      .mockResolvedValueOnce({ data: { status: "ACTIVE", externalEffects: false }, error: null });
    render(<PatientPrincipalSelfBindingCard empresaId="empresa-1" />);
    fireEvent.click(screen.getByRole("button", { name: "Revisar minha associação" }));
    await screen.findByText("***6789");
    fireEvent.click(screen.getAllByRole("checkbox")[0]);
    fireEvent.change(screen.getByLabelText("Motivo da revisão"), {
      target: { value: "Revisar minha identidade própria" },
    });
    fireEvent.change(screen.getByLabelText("Motivo da minha aprovação explícita"), {
      target: { value: "Autorizo o vínculo em meu nome" },
    });
    fireEvent.click(screen.getAllByRole("checkbox")[1]);
    fireEvent.click(screen.getByRole("button", { name: "Solicitar vínculo pendente" }));

    await waitFor(() => expect(screen.getByRole("alert")).toBeInTheDocument());
    expect(screen.queryByText(/Solicitação pendente criada/)).not.toBeInTheDocument();
  });
});
