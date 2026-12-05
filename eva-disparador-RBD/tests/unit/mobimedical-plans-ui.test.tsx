import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import MobiMedicalPlansV11Page from "@/pages/v11/MobiMedicalPlansV11Page";

const mocks = vi.hoisted(() => ({
  runtime: { data: { empresaId: "empresa-1" }, isLoading: false, isError: false },
  query: {
    data: { plans: [] as any[], permissions: { canManage: true, canActivate: true } },
    isLoading: false,
    isError: false,
    refetch: vi.fn(),
  },
  command: { isPending: false, mutateAsync: vi.fn() },
}));

vi.mock("@/hooks/useEvaV11Runtime", () => ({ useEvaV11Runtime: () => mocks.runtime }));
vi.mock("@/lib/eva/mobimedical-plan-offers", () => ({
  useMobiMedicalPlanOffers: () => ({ query: mocks.query, command: mocks.command }),
}));

afterEach(() => {
  cleanup();
  mocks.command.mutateAsync.mockReset();
  mocks.query.refetch.mockReset();
  mocks.runtime.data = { empresaId: "empresa-1" };
  mocks.query.data = { plans: [], permissions: { canManage: true, canActivate: true } };
});

function renderPage() {
  return render(
    <MemoryRouter>
      <MobiMedicalPlansV11Page />
    </MemoryRouter>,
  );
}

const pendingIndividual = {
  id: "f465f856-9bd3-4033-98c6-e00c5ce63dc7",
  name: "P.A. Individual",
  amountCents: 3990,
  billingInterval: "monthly",
  legacySource: "gestor_clinica_catalog",
  legacyId: "pa_individual",
  commercialState: "PENDENTE DE LIBERACAO",
};
const activeIndividual = { ...pendingIndividual, commercialState: "ATIVO" };

describe("MobiMedical plans UI", () => {
  it("requires confirmation and reason before binding an active canonical plan", async () => {
    mocks.query.data = {
      plans: [activeIndividual],
      permissions: { canManage: true, canActivate: true, canBindPatientCatalog: true },
    };
    renderPage();
    fireEvent.click(screen.getByRole("button", { name: "Vincular ao portal do paciente" }));
    expect(screen.getByRole("button", { name: "Confirmar vínculo" })).toBeDisabled();
    fireEvent.click(screen.getByRole("checkbox", { name: /Confirmo o vínculo/i }));
    fireEvent.change(screen.getByLabelText("Motivo do vínculo"), {
      target: { value: "Aprovação C-Level" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Confirmar vínculo" }));
    await waitFor(() =>
      expect(mocks.command.mutateAsync).toHaveBeenCalledWith(
        expect.objectContaining({
          action: "approve_patient_catalog",
          offer_id: activeIndividual.id,
          plan_code: "INDIVIDUAL",
          reason: "Aprovação C-Level",
        }),
      ),
    );
  });
  it("asks whether a new R$ 39,90 offer is Individual or Empresa 1 vida", async () => {
    mocks.query.data = {
      plans: [
        {
          ...activeIndividual,
          id: "a0000000-0000-4000-8000-0000000000e1",
          name: "Empresa 1 vida",
          legacySource: "eva_mobimedical_plan_control",
          legacyId: "b0000000-0000-4000-8000-000000000001",
        },
      ],
      permissions: { canManage: true, canActivate: true, canBindPatientCatalog: true },
    };
    renderPage();
    fireEvent.click(screen.getByRole("button", { name: "Vincular ao portal do paciente" }));
    fireEvent.click(screen.getByRole("checkbox", { name: /Confirmo o vínculo/i }));
    fireEvent.change(screen.getByLabelText("Motivo do vínculo"), {
      target: { value: "Aprovação C-Level" },
    });
    expect(screen.getByRole("button", { name: "Confirmar vínculo" })).toBeDisabled();
    fireEvent.click(screen.getByRole("radio", { name: /Empresa 1 vida/ }));
    fireEvent.click(screen.getByRole("button", { name: "Confirmar vínculo" }));
    await waitFor(() =>
      expect(mocks.command.mutateAsync).toHaveBeenCalledWith(
        expect.objectContaining({ action: "approve_patient_catalog", plan_code: "COMPANY_1" }),
      ),
    );
  });
  it("reuses the existing P.A. Individual offer as pending instead of representing it as active", () => {
    mocks.query.data = {
      plans: [pendingIndividual],
      permissions: { canManage: true, canActivate: true },
    };
    renderPage();
    expect(screen.getByText("P.A. Individual")).toBeInTheDocument();
    expect(screen.getByText(/R\$ 39,90\/mês/)).toBeInTheDocument();
    expect(screen.getByText("PENDENTE DE LIBERAÇÃO")).toBeInTheDocument();
    expect(screen.queryByText("ATIVO")).not.toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Ativar" })).toBeEnabled();
  });

  it("shows an explicit commercial-only confirmation before activation", () => {
    mocks.query.data = {
      plans: [pendingIndividual],
      permissions: { canManage: true, canActivate: true },
    };
    renderPage();
    fireEvent.click(screen.getByRole("button", { name: "Ativar" }));
    expect(screen.getByRole("region", { name: "Confirmar ativação" })).toHaveTextContent(
      "apenas solicita a liberação comercial",
    );
    expect(
      screen.getByText(/Não cria checkout, cobrança, contrato ou benefício/),
    ).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Confirmar liberação comercial" })).toBeDisabled();
  });

  it("sends a paused upsert with the reason supplied in the real form", () => {
    mocks.query.data = {
      plans: [],
      permissions: { canManage: true, canActivate: true, canBindPatientCatalog: true },
    };
    renderPage();
    fireEvent.click(screen.getByRole("button", { name: "Novo plano" }));
    fireEvent.change(screen.getByLabelText("Nome"), { target: { value: "Novo plano" } });
    fireEvent.change(screen.getByLabelText("Preço (R$)"), { target: { value: "49,90" } });
    fireEvent.change(screen.getByLabelText("Motivo do ajuste"), {
      target: { value: "Aprovação comercial" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Salvar como pausado" }));
    expect(mocks.command.mutateAsync).toHaveBeenCalledWith(
      expect.objectContaining({
        action: "upsert",
        amount_cents: 4990,
        billing_interval: "monthly",
        reason: "Aprovação comercial",
      }),
    );
  });

  it("keeps a paused plan out of the active presentation", () => {
    mocks.query.data = {
      plans: [{ ...pendingIndividual, commercialState: "PAUSADO" }],
      permissions: { canManage: true, canActivate: true },
    };
    renderPage();
    expect(screen.getByText("PAUSADO")).toBeInTheDocument();
    expect(screen.queryByText("ATIVO")).not.toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Ativar" })).toBeEnabled();
  });

  it("uses server-derived permissions to gate management and owner activation", () => {
    mocks.query.data = {
      plans: [pendingIndividual],
      permissions: { canManage: false, canActivate: false },
    };
    renderPage();
    expect(screen.getByRole("button", { name: "Novo plano" })).toBeDisabled();
    expect(screen.getByRole("button", { name: "Editar" })).toBeDisabled();
    expect(screen.getByRole("button", { name: "Ativar" })).toBeDisabled();
  });

  it("reuses the same idempotency key when an identical save is retried after an ambiguous failure", async () => {
    mocks.query.data = { plans: [], permissions: { canManage: true, canActivate: true } };
    mocks.command.mutateAsync.mockRejectedValueOnce(new Error("network"));
    renderPage();
    fireEvent.click(screen.getByRole("button", { name: "Novo plano" }));
    fireEvent.change(screen.getByLabelText("Nome"), { target: { value: "Novo plano" } });
    fireEvent.change(screen.getByLabelText("Preço (R$)"), { target: { value: "49,90" } });
    fireEvent.change(screen.getByLabelText("Motivo do ajuste"), {
      target: { value: "Aprovação comercial" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Salvar como pausado" }));
    await waitFor(() =>
      expect(screen.getByText(/O comando não foi confirmado/)).toBeInTheDocument(),
    );
    fireEvent.click(screen.getByRole("button", { name: "Salvar como pausado" }));
    await waitFor(() => expect(mocks.command.mutateAsync).toHaveBeenCalledTimes(2));
    expect(mocks.command.mutateAsync.mock.calls[1][0].idempotency_key).toBe(
      mocks.command.mutateAsync.mock.calls[0][0].idempotency_key,
    );
  });

  it("closes an old-company form when the selected empresa changes", async () => {
    mocks.query.data = { plans: [], permissions: { canManage: true, canActivate: true } };
    const view = renderPage();
    fireEvent.click(screen.getByRole("button", { name: "Novo plano" }));
    expect(screen.getByRole("region", { name: "Criar plano" })).toBeInTheDocument();
    mocks.runtime.data = { empresaId: "empresa-2" };
    view.rerender(
      <MemoryRouter>
        <MobiMedicalPlansV11Page />
      </MemoryRouter>,
    );
    await waitFor(() =>
      expect(screen.queryByRole("region", { name: "Criar plano" })).not.toBeInTheDocument(),
    );
  });

  it("does not restore a failed retry when an old-company command rejects after the context switch", async () => {
    mocks.query.data = { plans: [], permissions: { canManage: true, canActivate: true } };
    let rejectCommand!: (error: Error) => void;
    mocks.command.mutateAsync.mockImplementationOnce(
      () =>
        new Promise((_resolve, reject) => {
          rejectCommand = reject;
        }),
    );
    const view = renderPage();
    fireEvent.click(screen.getByRole("button", { name: "Novo plano" }));
    fireEvent.change(screen.getByLabelText("Nome"), { target: { value: "Plano anterior" } });
    fireEvent.change(screen.getByLabelText("Preço (R$)"), { target: { value: "39,90" } });
    fireEvent.change(screen.getByLabelText("Motivo do ajuste"), { target: { value: "Teste" } });
    fireEvent.click(screen.getByRole("button", { name: "Salvar como pausado" }));
    await waitFor(() => expect(mocks.command.mutateAsync).toHaveBeenCalledOnce());
    mocks.runtime.data = { empresaId: "empresa-2" };
    view.rerender(
      <MemoryRouter>
        <MobiMedicalPlansV11Page />
      </MemoryRouter>,
    );
    rejectCommand(new Error("network"));
    await waitFor(() =>
      expect(screen.queryByText(/O comando não foi confirmado/)).not.toBeInTheDocument(),
    );
  });
});
