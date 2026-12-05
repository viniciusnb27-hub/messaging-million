import { cleanup, render, screen } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
const state = vi.hoisted(() => ({ context: null as any, loading: false, error: null as any }));
vi.mock("@/hooks/usePatientAuth", () => ({
  usePatientCompatibleAuth: () => ({ user: { id: "patient-a" } }),
}));
vi.mock("@/lib/patient-plan-client", () => ({
  isSafePatientPaymentUrl: (value: unknown) =>
    typeof value === "string" && value.startsWith("https://www.asaas.com/"),
  usePatientPlanContext: () => ({
    data: state.context,
    isLoading: state.loading,
    error: state.error,
    refetch: vi.fn(),
  }),
  usePatientPlanCheckout: () => ({ isPending: false, mutateAsync: vi.fn() }),
  usePatientPlanResume: () => ({ isPending: false, mutateAsync: vi.fn() }),
  usePatientPlanIdentityConfirm: () => ({ isPending: false, mutateAsync: vi.fn() }),
  usePatientPlanDependentClaim: () => ({ isPending: false, mutateAsync: vi.fn() }),
  usePatientPlanDependentSlotAssign: () => ({ isPending: false, mutateAsync: vi.fn() }),
  usePatientPlanChangeContext: () => ({ data: undefined }),
  usePatientPlanChangeRequest: () => ({ isPending: false, mutateAsync: vi.fn() }),
  usePatientPlanChangeCancel: () => ({ isPending: false, mutateAsync: vi.fn() }),
  usePatientPlanUpgradeContext: () => ({ data: undefined }),
  usePatientPlanUpgrade: () => ({ isPending: false, mutateAsync: vi.fn() }),
  usePatientPlanAnnualContext: () => ({ data: undefined }),
  usePatientPlanAnnual: () => ({ isPending: false, mutateAsync: vi.fn() }),
  usePatientPlanDependentSlotRemove: () => ({ isPending: false, mutateAsync: vi.fn() }),
  usePatientPlanDependentRemoveContext: () => ({ data: undefined }),
}));
vi.mock("@/components/patient/PatientPlanSelector", () => ({ default: () => <div>selector</div> }));
import PatientPlansPanel from "@/components/patient/PatientPlansPanel";
afterEach(() => {
  cleanup();
  state.context = null;
  state.loading = false;
  state.error = null;
});
const base = (financial: any, dependent = false) => ({
  plans: [],
  contracts: [],
  dependent,
  externalEffects: false,
  financial,
});
describe("patient financial portal runtime", () => {
  it.each(["PAGANTE", "ATRASADO", "CANCELADO"] as const)("renders %s safely", (status) => {
    state.context = base({
      status,
      amountCents: 3990,
      coverageUntil: "2026-12-31",
      nextDueDate: "2026-11-01",
      paymentUrl: "https://www.asaas.com/c/approved",
      // A cancelled plan still inside its paid month keeps its status card.
      canConsultPaid: status !== "ATRASADO",
    });
    render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    expect(screen.getByRole("heading")).toBeInTheDocument();
    if (status === "ATRASADO")
      expect(screen.getByRole("link", { name: /pagar com pix/i })).toBeInTheDocument();
    if (status !== "ATRASADO")
      expect(screen.queryByRole("link", { name: /pagar/i })).not.toBeInTheDocument();
  });
  it("tells a cancelled plan in its last paid month when it can contract again", () => {
    state.context = base({
      status: "CANCELADO",
      coverageUntil: "2026-12-31T12:00:00Z",
      canConsultPaid: true,
    });
    render(<PatientPlansPanel covered onClinicalRefresh={vi.fn()} />);
    expect(screen.getByText(/novo plano aqui depois de 31\/12\/2026/)).toBeInTheDocument();
    expect(screen.queryByText("selector")).not.toBeInTheDocument();
  });
  it("lets a cancelled plan whose access ended contract again in the portal", () => {
    state.context = {
      ...base({ status: "CANCELADO", canConsultPaid: false }),
      plans: [
        {
          planCode: "INDIVIDUAL",
          amountCents: 3990,
          totalLives: 1,
          dependentSlots: 0,
          available: true,
        },
      ],
    };
    render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    expect(screen.getByText(/plano anterior foi cancelado/)).toBeInTheDocument();
    expect(screen.getByText("selector")).toBeInTheDocument();
    expect(screen.queryByText(/chame a equipe/i)).not.toBeInTheDocument();
  });
  it("renders pending without financial payment action", () => {
    state.context = base({ status: "PENDENTE" });
    render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    expect(screen.getByText(/ainda não estão liberados para contratar/i)).toBeInTheDocument();
    expect(screen.queryByRole("link", { name: /pagar/i })).not.toBeInTheDocument();
    expect(screen.getByRole("link", { name: /falar com a equipe/i })).toBeInTheDocument();
  });
  it("never gives a dependent a payment action", () => {
    state.context = base(
      { status: "ATRASADO", paymentUrl: "https://www.asaas.com/c/approved" },
      true,
    );
    render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    expect(screen.queryByRole("link")).not.toBeInTheDocument();
  });
  it("keeps the financial card visible when clinical coverage already exists", () => {
    state.context = base({ status: "PAGANTE", amountCents: 3990 }, true);
    render(<PatientPlansPanel covered onClinicalRefresh={vi.fn()} />);
    expect(screen.getByRole("heading", { name: /plano ativo/i })).toBeInTheDocument();
  });
  it("allows the holder to fill only unclaimed dependent slots", () => {
    state.context = base({
      status: "PAGANTE",
      role: "holder",
      contractId: "contract-a",
      dependentSlotsDetail: [
        { slotNo: 1, claimed: false },
        { slotNo: 2, claimed: true },
      ],
    });
    render(<PatientPlansPanel covered onClinicalRefresh={vi.fn()} />);
    expect(screen.getByLabelText(/Dependente 1: CPF já informado/i)).toBeInTheDocument();
    expect(screen.queryByLabelText(/dependente 2/i)).not.toBeInTheDocument();
    expect(screen.getByRole("button", { name: /salvar dependente 1/i })).toBeDisabled();
  });
  it("opens every paid dependent slot even when no CPF was given at checkout", () => {
    state.context = base({
      status: "PAGANTE",
      role: "holder",
      contractId: "contract-a",
      dependentSlotsDetail: [],
      dependentCapacity: 3,
    });
    render(<PatientPlansPanel covered onClinicalRefresh={vi.fn()} />);
    for (const slot of [1, 2, 3])
      expect(screen.getByLabelText(`CPF do dependente ${slot}`)).toBeInTheDocument();
    expect(
      screen.getByText(/Nenhum dependente vinculado ainda.*3 vagas de dependente/),
    ).toBeInTheDocument();
  });
  it("never opens dependent slots on a post-paid company life or a cancelled plan", () => {
    for (const financial of [
      { status: "PAGANTE", role: "holder", contractId: "c", postpaid: true, dependentCapacity: 3 },
      {
        status: "CANCELADO",
        role: "holder",
        contractId: "c",
        canConsultPaid: true,
        dependentCapacity: 3,
      },
    ]) {
      state.context = base(financial);
      render(<PatientPlansPanel covered onClinicalRefresh={vi.fn()} />);
      expect(screen.queryByLabelText(/dependente/i)).not.toBeInTheDocument();
      cleanup();
    }
  });
  it("does not expose dependent slot editing to a dependent", () => {
    state.context = base(
      {
        status: "PAGANTE",
        role: "dependent",
        contractId: "contract-a",
        dependentSlotsDetail: [{ slotNo: 1, claimed: false }],
      },
      true,
    );
    render(<PatientPlansPanel covered onClinicalRefresh={vi.fn()} />);
    expect(screen.queryByLabelText(/CPF do dependente/i)).not.toBeInTheDocument();
  });
  it("does not render an unsafe payment URL", () => {
    state.context = base({ status: "ATRASADO", paymentUrl: "javascript:alert(1)" });
    render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    expect(screen.queryByRole("link", { name: /pagar/i })).not.toBeInTheDocument();
  });
  it("shows loading and error states", () => {
    state.loading = true;
    render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    expect(screen.getByText(/conferindo planos/i)).toBeInTheDocument();
    cleanup();
    state.loading = false;
    state.error = new Error("network");
    render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    expect(screen.getByText(/não foi possível conferir/i)).toBeInTheDocument();
  });
  it("shows the next due date as the calendar day, not the day before", () => {
    state.context = base({ status: "PAGANTE", nextDueDate: "2026-11-01" });
    render(<PatientPlansPanel covered onClinicalRefresh={vi.fn()} />);
    expect(screen.getByText("Próximo vencimento: 01/11/2026")).toBeInTheDocument();
  });
  it("tells a post-paid company life that the company pays", () => {
    state.context = base({ status: "PAGANTE", postpaid: true, role: "holder" });
    render(<PatientPlansPanel covered onClinicalRefresh={vi.fn()} />);
    expect(screen.getByText(/Plano pago pela empresa/)).toBeInTheDocument();
    expect(screen.queryByText(/mudar de plano/)).not.toBeInTheDocument();
  });
  it("does not ask a late post-paid life to pay the company invoice", () => {
    state.context = base({ status: "ATRASADO", postpaid: true, role: "holder" });
    render(
      <PatientPlansPanel
        view="home"
        covered={false}
        onClinicalRefresh={vi.fn()}
        onOpenFinance={vi.fn()}
      />,
    );
    expect(screen.getByText(/você não precisa pagar nada/)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Abrir Financeiro" })).not.toBeInTheDocument();
  });
});
