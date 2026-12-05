import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import type { ReactNode } from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const m = vi.hoisted(() => ({
  terms: vi.fn(),
  lives: vi.fn(),
  add: vi.fn(),
  remove: vi.fn(),
}));

vi.mock("@/hooks/usePatientAuth", () => ({
  usePatientCompatibleAuth: () => ({ user: { id: "patient" } }),
}));
vi.mock("@/lib/patient-contract-client", () => {
  class PatientContractError extends Error {
    constructor(public readonly code: string) {
      super(code);
    }
  }
  return {
    PatientContractError,
    fetchPatientContractTerms: m.terms,
    fetchPatientCancellationQuote: vi.fn(),
    confirmPatientCancellation: vi.fn(),
    acceptPatientSalesProposal: vi.fn(),
    acceptPatientPostpaidBilling: vi.fn(),
  };
});
vi.mock("@/lib/patient-postpaid-lives-client", () => ({
  fetchPatientPostpaidLives: m.lives,
  addPatientPostpaidLife: m.add,
  removePatientPostpaidLife: m.remove,
}));
vi.mock("@/lib/patient-plan-client", () => ({
  isSafePatientPaymentUrl: () => false,
  usePatientPlanResume: () => ({ mutateAsync: vi.fn(), isPending: false }),
}));

import { PatientCompanyLivesSection } from "@/components/patient/PatientFinanceSections";
import { PatientContractError } from "@/lib/patient-contract-client";

function wrap(node: ReactNode) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(<QueryClientProvider client={client}>{node}</QueryClientProvider>);
}

const postpaid = {
  contractId: "contract-company",
  planCode: "COMPANY",
  status: "active",
  billingMode: "POSTPAID",
  livesCount: 3,
  monthlyAmountCents: 14970,
  fidelityMonths: 12,
  fidelityStartsOn: "2026-10-19",
  fidelityEndsOn: "2027-10-19",
  termsVersionId: "portal-paciente-termos-v1",
  cancellation: null,
  billingAcceptanceRequired: false,
  billingAcceptedAt: "2026-10-19T12:00:00Z",
  invoices: [],
};
const roster = {
  contractId: "contract-company",
  livesCount: 3,
  livesUsed: 2,
  open: true,
  lives: [
    { lifeId: "life-1", cpfMasked: "***.***.***-25", linked: true, addedAt: "2026-10-19" },
    { lifeId: "life-2", cpfMasked: "***.***.***-07", linked: false, addedAt: "2026-10-19" },
  ],
};

beforeEach(() => {
  m.terms.mockResolvedValue([postpaid]);
  m.lives.mockResolvedValue(roster);
});
afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

describe("Vidas da empresa", () => {
  it("lists the lives of an accepted post-paid contract with masked CPF and status", async () => {
    wrap(<PatientCompanyLivesSection />);

    expect(await screen.findByText("2 de 3 vidas")).toBeTruthy();
    expect(screen.getByRole("heading", { name: "Vidas da empresa" })).toBeTruthy();
    expect(m.lives).toHaveBeenCalledWith("contract-company");
    const list = screen.getByRole("list", { name: "Vidas cadastradas" });
    expect(within(list).getByText("CPF ***.***.***-25")).toBeTruthy();
    expect(within(list).getByText("Vinculada: já entrou no portal")).toBeTruthy();
    expect(within(list).getByText("CPF ***.***.***-07")).toBeTruthy();
    expect(within(list).getByText("Aguardando o primeiro acesso")).toBeTruthy();
  });

  it("stays hidden for prepaid contracts and before the billing acceptance", async () => {
    m.terms.mockResolvedValue([
      { ...postpaid, contractId: "prepaid", billingMode: "PREPAID", billingAcceptedAt: null },
      {
        ...postpaid,
        contractId: "not-accepted",
        billingAcceptanceRequired: true,
        billingAcceptedAt: null,
      },
    ]);
    const { container } = wrap(<PatientCompanyLivesSection />);

    await waitFor(() => expect(m.terms).toHaveBeenCalled());
    expect(container.innerHTML).toBe("");
    expect(m.lives).not.toHaveBeenCalled();
  });

  it("stays hidden while the lives RPC is not deployed", async () => {
    m.lives.mockResolvedValue(null);
    const { container } = wrap(<PatientCompanyLivesSection />);

    await waitFor(() => expect(m.lives).toHaveBeenCalled());
    expect(container.querySelector("article")).toBeNull();
  });

  it("adds a life by CPF and shows the new roster", async () => {
    m.add.mockResolvedValue({
      ...roster,
      livesUsed: 3,
      lives: [
        ...roster.lives,
        { lifeId: "life-3", cpfMasked: "***.***.***-35", linked: false, addedAt: "2026-10-19" },
      ],
    });
    wrap(<PatientCompanyLivesSection />);

    const input = await screen.findByLabelText("CPF da pessoa");
    fireEvent.change(input, { target: { value: "52998224725" } });
    expect((input as HTMLInputElement).value).toBe("529.982.247-25");
    const phone = screen.getByLabelText("Celular da pessoa");
    fireEvent.change(phone, { target: { value: "41992345678" } });
    expect((phone as HTMLInputElement).value).toBe("(41) 99234-5678");
    fireEvent.click(screen.getByRole("button", { name: "Adicionar vida" }));

    await waitFor(() =>
      expect(m.add).toHaveBeenCalledWith("contract-company", "52998224725", "41992345678"),
    );
    expect(await screen.findByText("3 de 3 vidas")).toBeTruthy();
    expect(screen.getByText("CPF ***.***.***-35")).toBeTruthy();
    expect(screen.getByRole("status").textContent).toContain("Vida adicionada");
    // Full contract: no more add form.
    expect(screen.queryByLabelText("CPF da pessoa")).toBeNull();
    expect(screen.getByText(/Todas as vidas do contrato estão em uso/)).toBeTruthy();
  });

  it("rejects an invalid CPF before calling the database", async () => {
    wrap(<PatientCompanyLivesSection />);

    fireEvent.change(await screen.findByLabelText("CPF da pessoa"), {
      target: { value: "11111111111" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Adicionar vida" }));

    expect((await screen.findByRole("status")).textContent).toContain("CPF válido");
    expect(m.add).not.toHaveBeenCalled();
  });

  it("requires a mobile phone for every life and asks for it before calling the database", async () => {
    wrap(<PatientCompanyLivesSection />);

    expect(await screen.findByLabelText("CPF da pessoa")).toBeRequired();
    expect(screen.getByLabelText("Celular da pessoa")).toBeRequired();
    fireEvent.change(screen.getByLabelText("CPF da pessoa"), {
      target: { value: "529.982.247-25" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Adicionar vida" }));
    expect((await screen.findByRole("status")).textContent).toContain(
      "Informe o celular do dependente",
    );

    fireEvent.change(screen.getByLabelText("Celular da pessoa"), {
      target: { value: "(41) 3234-5678" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Adicionar vida" }));
    await waitFor(() =>
      expect(screen.getByRole("status").textContent).toContain("Confira o celular do dependente"),
    );
    expect(m.add).not.toHaveBeenCalled();
  });

  it("explains in Portuguese a phone refusal that comes from the database", async () => {
    m.add.mockRejectedValue(new PatientContractError("patient_dependent_phone_required"));
    wrap(<PatientCompanyLivesSection />);

    fireEvent.change(await screen.findByLabelText("CPF da pessoa"), {
      target: { value: "529.982.247-25" },
    });
    fireEvent.change(screen.getByLabelText("Celular da pessoa"), {
      target: { value: "41992345678" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Adicionar vida" }));

    expect((await screen.findByRole("status")).textContent).toContain("use o celular do titular");
  });

  it("explains a refused add", async () => {
    m.add.mockRejectedValue(new PatientContractError("operation_denied"));
    wrap(<PatientCompanyLivesSection />);

    fireEvent.change(await screen.findByLabelText("CPF da pessoa"), {
      target: { value: "529.982.247-25" },
    });
    fireEvent.change(screen.getByLabelText("Celular da pessoa"), {
      target: { value: "41992345678" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Adicionar vida" }));

    expect((await screen.findByRole("status")).textContent).toContain(
      "Confira se ainda há vagas no contrato",
    );
  });

  it("removes a life only after confirmation", async () => {
    m.remove.mockResolvedValue({ ...roster, livesUsed: 1, lives: [roster.lives[0]] });
    wrap(<PatientCompanyLivesSection />);

    fireEvent.click(await screen.findByRole("button", { name: "Remover CPF ***.***.***-07" }));
    expect(m.remove).not.toHaveBeenCalled();
    const confirm = screen.getByRole("group", { name: "Confirmar remoção" });
    fireEvent.click(within(confirm).getByRole("button", { name: "Manter" }));
    expect(screen.queryByRole("group", { name: "Confirmar remoção" })).toBeNull();
    expect(m.remove).not.toHaveBeenCalled();

    fireEvent.click(screen.getByRole("button", { name: "Remover CPF ***.***.***-07" }));
    fireEvent.click(screen.getByRole("button", { name: "Confirmar remoção" }));

    await waitFor(() => expect(m.remove).toHaveBeenCalledWith("contract-company", "life-2"));
    expect(await screen.findByText("1 de 3 vidas")).toBeTruthy();
    expect(screen.queryByText("CPF ***.***.***-07")).toBeNull();
    expect(screen.getByRole("status").textContent).toContain("Vida removida");
  });

  it("keeps the roster read-only when the contract no longer takes lives", async () => {
    m.lives.mockResolvedValue({ ...roster, open: false });
    wrap(<PatientCompanyLivesSection />);

    expect(await screen.findByText("Este contrato não aceita novas vidas.")).toBeTruthy();
    expect(screen.queryByLabelText("CPF da pessoa")).toBeNull();
  });
});
