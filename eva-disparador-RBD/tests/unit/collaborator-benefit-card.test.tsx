import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { CollaboratorBenefitCard } from "@/components/eva/CollaboratorBenefitCard";

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc: mocks.rpc } }));

const overview = (rows: Array<Record<string, unknown>>) => ({
  data: { collaborators: rows, dependentsIncluded: false, externalEffects: false },
  error: null,
});
const staff = {
  userId: "user-staff",
  name: "Daniel Exemplo",
  role: "c_level",
  eligible: true,
  status: "NOT_GRANTED",
  benefitId: null,
  patientAccessActive: false,
  blockers: ["PHONE_MISSING"],
};

beforeEach(() => mocks.rpc.mockReset());
afterEach(cleanup);

describe("CollaboratorBenefitCard", () => {
  it("does not take a typed mobile: the phone must be on the collaborator account", async () => {
    mocks.rpc.mockResolvedValueOnce(overview([staff]));
    render(<CollaboratorBenefitCard empresaId="empresa-1" />);
    expect(
      await screen.findByText(
        "Falta o celular na conta do colaborador (ele cadastra no próprio acesso)",
      ),
    ).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Conceder" })).toBeDisabled();
    expect(screen.queryByLabelText("Celular de Daniel Exemplo")).not.toBeInTheDocument();
  });

  it("grants in one click when nothing blocks", async () => {
    mocks.rpc
      .mockResolvedValueOnce(overview([{ ...staff, blockers: [] }]))
      .mockResolvedValueOnce({ data: { status: "GRANTED", benefitId: "b1" }, error: null })
      .mockResolvedValueOnce(
        overview([{ ...staff, status: "PAGANTE", benefitId: "b1", blockers: [] }]),
      );
    render(<CollaboratorBenefitCard empresaId="empresa-1" />);
    fireEvent.click(await screen.findByRole("button", { name: "Conceder" }));
    expect(await screen.findByText("Cortesia de Daniel Exemplo concedida.")).toBeInTheDocument();
    expect(mocks.rpc.mock.calls[1]).toEqual([
      "eva_collaborator_benefit_grant",
      {
        p_empresa: "empresa-1",
        p_user_id: "user-staff",
        p_reason: "Cortesia — equipe interna concedida pelo C-Level",
      },
    ]);
    expect(await screen.findByText("Ativo")).toBeInTheDocument();
    expect(screen.getByText(/Falta ativar o acesso no portal/)).toBeInTheDocument();
  });

  it("explains that only the EVA owner grants", async () => {
    mocks.rpc.mockResolvedValueOnce(overview([{ ...staff, blockers: [] }])).mockResolvedValueOnce({
      data: null,
      error: { message: "collaborator_benefit_owner_required", code: "42501" },
    });
    render(<CollaboratorBenefitCard empresaId="empresa-1" />);
    fireEvent.click(await screen.findByRole("button", { name: "Conceder" }));
    expect(await screen.findByRole("alert")).toHaveTextContent(
      "Só o dono da EVA concede a cortesia.",
    );
  });

  it("hides the grant buttons from whoever is not the EVA owner", async () => {
    mocks.rpc.mockResolvedValueOnce(overview([{ ...staff, blockers: [] }]));
    render(<CollaboratorBenefitCard empresaId="empresa-1" canGrant={false} />);
    expect(await screen.findByText("Daniel Exemplo")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Conceder" })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Conceder a todos" })).not.toBeInTheDocument();
    expect(screen.getByText("Só o dono da EVA concede a cortesia.")).toBeInTheDocument();
  });

  it("explains a blocked grant and revokes an active benefit", async () => {
    mocks.rpc
      .mockResolvedValueOnce(
        overview([
          { ...staff, userId: "u2", name: "Vendedora", blockers: ["CPF_MISSING", "LEAD_MISSING"] },
          {
            ...staff,
            userId: "u3",
            name: "Gestor",
            status: "PAGANTE",
            benefitId: "b3",
            blockers: [],
          },
        ]),
      )
      .mockResolvedValueOnce({
        data: { results: [], granted: 0, blocked: 1, externalEffects: false },
        error: null,
      })
      .mockResolvedValueOnce(overview([]))
      .mockResolvedValueOnce({ data: { status: "REVOKED" }, error: null })
      .mockResolvedValueOnce(overview([]));
    render(<CollaboratorBenefitCard empresaId="empresa-1" />);
    expect(
      await screen.findByText(
        "Falta o CPF no cadastro da equipe; Cadastre o colaborador como lead no CRM com esse celular",
      ),
    ).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Conceder a todos" }));
    await waitFor(() =>
      expect(mocks.rpc).toHaveBeenCalledWith("eva_collaborator_benefit_grant_all", {
        p_empresa: "empresa-1",
        p_reason: "Cortesia — equipe interna concedida à equipe",
      }),
    );
    await waitFor(() => expect(mocks.rpc).toHaveBeenCalledTimes(3));
  });

  it("shows a clear message when the caller is not the C-Level", async () => {
    mocks.rpc.mockResolvedValueOnce({ data: null, error: { message: "denied" } });
    render(<CollaboratorBenefitCard empresaId="empresa-1" />);
    expect(await screen.findByRole("alert")).toHaveTextContent(
      "Não foi possível carregar a cortesia.",
    );
  });
});
