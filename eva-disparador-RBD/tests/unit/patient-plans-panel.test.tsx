import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import PatientPlansPanel from "../../src/components/patient/PatientPlansPanel";

const mocks = vi.hoisted(() => ({
  context: vi.fn(),
  checkout: vi.fn(),
  resume: vi.fn(),
  confirm: vi.fn(),
  claim: vi.fn(),
  assignSlot: vi.fn(),
  removeSlot: vi.fn(),
  removeContext: vi.fn(),
  upgrade: vi.fn(() => ({ data: undefined as unknown })),
  user: { id: "user-1" },
}));
vi.mock("@/hooks/usePatientAuth", () => ({
  usePatientCompatibleAuth: () => ({ user: mocks.user }),
}));
vi.mock("@/lib/patient-plan-client", () => ({
  isSafePatientPaymentUrl: (v: unknown) =>
    typeof v === "string" && /^https:\/\/(www\.)?asaas\.com\//.test(v),
  usePatientPlanContext: () => mocks.context(),
  usePatientPlanCheckout: () => mocks.checkout(),
  usePatientPlanResume: () => mocks.resume(),
  usePatientPlanIdentityConfirm: () => mocks.confirm(),
  usePatientPlanDependentClaim: () => mocks.claim(),
  usePatientPlanDependentSlotAssign: () => mocks.assignSlot(),
  usePatientPlanChangeContext: () => ({ data: undefined }),
  usePatientPlanChangeRequest: () => ({ isPending: false, mutateAsync: vi.fn() }),
  usePatientPlanChangeCancel: () => ({ isPending: false, mutateAsync: vi.fn() }),
  usePatientPlanUpgradeContext: () => mocks.upgrade(),
  usePatientPlanUpgrade: () => ({ isPending: false, mutateAsync: vi.fn() }),
  usePatientPlanAnnualContext: () => ({ data: undefined }),
  usePatientPlanAnnual: () => ({ isPending: false, mutateAsync: vi.fn() }),
  usePatientPlanDependentSlotRemove: () => mocks.removeSlot(),
  usePatientPlanDependentRemoveContext: () => mocks.removeContext(),
}));
const plan = (code: "INDIVIDUAL" | "DUAL" | "FAMILY", available = true) => ({
  planCode: code,
  amountCents: code === "INDIVIDUAL" ? 3990 : code === "DUAL" ? 5990 : 8990,
  totalLives: code === "INDIVIDUAL" ? 1 : code === "DUAL" ? 2 : 3,
  dependentSlots: code === "INDIVIDUAL" ? 0 : code === "DUAL" ? 1 : 2,
  available,
});
const base = (extra = {}) => ({
  data: { plans: [plan("INDIVIDUAL")], contracts: [], externalEffects: false, ...extra },
  isLoading: false,
  error: null,
  refetch: vi.fn().mockResolvedValue(undefined),
});

describe("PatientPlansPanel", () => {
  beforeEach(() => {
    mocks.context.mockReturnValue(base());
    mocks.checkout.mockReturnValue({ isPending: false, mutateAsync: vi.fn() });
    mocks.resume.mockReturnValue({ isPending: false, mutateAsync: vi.fn() });
    mocks.confirm.mockReturnValue({ isPending: false, mutateAsync: vi.fn() });
    mocks.claim.mockReturnValue({
      isPending: false,
      mutateAsync: vi.fn().mockResolvedValue({ claimed: false }),
    });
    mocks.assignSlot.mockReturnValue({ isPending: false, mutateAsync: vi.fn() });
    mocks.removeSlot.mockReturnValue({ isPending: false, mutateAsync: vi.fn() });
    mocks.removeContext.mockReturnValue({ data: undefined });
  });
  afterEach(() => {
    cleanup();
    vi.clearAllMocks();
  });
  it("uses only approved server plans", () => {
    mocks.context.mockReturnValue(base({ plans: [plan("INDIVIDUAL"), plan("FAMILY", false)] }));
    render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    expect(screen.getByText(/Individual/)).toBeTruthy();
    expect(screen.getByRole("radio", { name: /Familiar/ })).toBeDisabled();
  });
  it("shows only a call to action on the start page, never the plan picker", () => {
    const onOpenFinance = vi.fn();
    render(
      <PatientPlansPanel
        view="home"
        covered={false}
        onClinicalRefresh={vi.fn()}
        onOpenFinance={onOpenFinance}
      />,
    );
    expect(screen.queryByRole("radio")).toBeNull();
    expect(screen.queryByText("Escolha seu plano")).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "Ver planos" }));
    expect(onOpenFinance).toHaveBeenCalledTimes(1);
  });
  it("pays a pending contract from the start page with the same resume, never a new charge", async () => {
    const mutateAsync = vi.fn().mockResolvedValue({
      status: "CREATED",
      paymentUrl: "https://asaas.com/i/existing",
      benefitActivated: false,
    });
    const checkoutAsync = vi.fn();
    mocks.checkout.mockReturnValue({ isPending: false, mutateAsync: checkoutAsync });
    mocks.resume.mockReturnValue({ isPending: false, mutateAsync });
    mocks.context.mockReturnValue(base({ contracts: [{ contractId: "contract-1" }] }));
    render(
      <PatientPlansPanel
        view="home"
        covered={false}
        onClinicalRefresh={vi.fn()}
        onOpenFinance={vi.fn()}
      />,
    );
    expect(screen.getByText("Pagamento do plano pendente")).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Ver o PIX para pagar" }));
    await waitFor(() => expect(mutateAsync).toHaveBeenCalledWith("contract-1"));
    expect(await screen.findByRole("link", { name: /pagar com pix/i })).toHaveAttribute(
      "href",
      "https://asaas.com/i/existing",
    );
    expect(checkoutAsync).not.toHaveBeenCalled();
  });
  it("offers the overdue PIX on the start page, and Financeiro as the second option", () => {
    const onOpenFinance = vi.fn();
    mocks.context.mockReturnValue(
      base({
        financial: { status: "ATRASADO", paymentUrl: "https://www.asaas.com/c/overdue" },
      }),
    );
    render(
      <PatientPlansPanel
        view="home"
        covered={false}
        onClinicalRefresh={vi.fn()}
        onOpenFinance={onOpenFinance}
      />,
    );
    expect(screen.getByRole("link", { name: "Pagar com PIX" })).toHaveAttribute(
      "href",
      "https://www.asaas.com/c/overdue",
    );
    fireEvent.click(screen.getByRole("button", { name: "Abrir Financeiro" }));
    expect(onOpenFinance).toHaveBeenCalledTimes(1);
  });
  it("never links an unsafe overdue payment URL on the start page", () => {
    mocks.context.mockReturnValue(
      base({ financial: { status: "ATRASADO", paymentUrl: "https://evil.example/pix" } }),
    );
    render(
      <PatientPlansPanel
        view="home"
        covered={false}
        onClinicalRefresh={vi.fn()}
        onOpenFinance={vi.fn()}
      />,
    );
    expect(screen.queryByRole("link")).toBeNull();
    expect(screen.getByRole("button", { name: "Abrir Financeiro" })).toBeTruthy();
  });
  it("keeps the CPF confirmation on the start page", () => {
    mocks.context.mockReturnValue(base({ identityRequired: true }));
    render(
      <PatientPlansPanel
        view="home"
        covered={false}
        onClinicalRefresh={vi.fn()}
        onOpenFinance={vi.fn()}
      />,
    );
    expect(screen.getByRole("button", { name: /confirmar cpf/i })).toBeTruthy();
  });
  it("shows nothing on the start page for an active plan or a dependent", () => {
    mocks.context.mockReturnValue(
      base({ financial: { status: "PAGANTE", role: "holder", contractId: "c" } }),
    );
    const first = render(
      <PatientPlansPanel view="home" covered onClinicalRefresh={vi.fn()} onOpenFinance={vi.fn()} />,
    );
    expect(first.container.firstChild).toBeNull();
    first.unmount();
    mocks.context.mockReturnValue(base({ dependent: true }));
    const second = render(
      <PatientPlansPanel
        view="home"
        covered={false}
        onClinicalRefresh={vi.fn()}
        onOpenFinance={vi.fn()}
      />,
    );
    expect(second.container.firstChild).toBeNull();
  });
  it("shows a visible upgrade shortcut on the start page when the database offers one", () => {
    mocks.context.mockReturnValue(
      base({ financial: { status: "PAGANTE", role: "holder", contractId: "c" } }),
    );
    mocks.upgrade.mockReturnValue({
      data: { enabled: true, pending: null, options: [{ planCode: "DUAL", totalLives: 2 }] },
    });
    const onOpenFinance = vi.fn();
    render(
      <PatientPlansPanel
        view="home"
        covered
        onClinicalRefresh={vi.fn()}
        onOpenFinance={onOpenFinance}
      />,
    );
    fireEvent.click(screen.getByRole("button", { name: "Fazer upgrade" }));
    expect(onOpenFinance).toHaveBeenCalledTimes(1);
    expect(sessionStorage.getItem("eva.portal.focus")).toBe("upgrade");
    sessionStorage.clear();
    mocks.upgrade.mockReturnValue({ data: undefined });
  });
  it("names the internal team courtesy plan in Financeiro", () => {
    mocks.context.mockReturnValue(
      base({
        financial: {
          status: "PAGANTE",
          role: "holder",
          contractId: null,
          coverageUntil: "2099-01-01T03:00:00Z",
          planLabel: "Cortesia — equipe interna",
        },
      }),
    );
    render(
      <PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} onOpenFinance={vi.fn()} />,
    );
    expect(screen.getByRole("heading", { name: "Plano ativo" })).toBeInTheDocument();
    expect(screen.getByText("Cortesia — equipe interna")).toBeInTheDocument();
  });

  it("shows the 30-day courtesy as Cortesia até DD/MM, without charge", () => {
    mocks.context.mockReturnValue(
      base({
        financial: {
          status: "PAGANTE",
          canConsultPaid: true,
          role: "holder",
          contractId: null,
          coverageUntil: "2099-11-23T03:00:00Z",
          planLabel: "Cortesia até 22/11",
          courtesy: { status: "ATIVA", lastDay: "2099-11-22" },
        },
      }),
    );
    render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    expect(screen.getByRole("heading", { name: "Plano ativo" })).toBeInTheDocument();
    expect(screen.getByText("Cortesia até 22/11")).toBeInTheDocument();
    // The instant coverageUntil is midnight of the next day: not shown as a second date.
    expect(screen.queryByText(/Coberto até/)).toBeNull();
    expect(screen.getByText(/Cortesia sem cobrança/)).toBeInTheDocument();
    expect(screen.queryByRole("radio")).toBeNull();
  });
  it("shows the C-Level courtesy as Cortesia, without charge and without an end date", () => {
    mocks.context.mockReturnValue(
      base({
        financial: {
          status: "PAGANTE",
          canConsultPaid: true,
          role: "holder",
          contractId: null,
          coverageUntil: "2099-12-01T03:00:00Z",
          planLabel: "Cortesia",
          permanentCourtesy: true,
        },
      }),
    );
    render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    expect(screen.getByRole("heading", { name: "Plano ativo" })).toBeInTheDocument();
    expect(screen.getByText("Cortesia")).toBeInTheDocument();
    expect(screen.queryByText(/Coberto até/)).toBeNull();
    expect(
      screen.getByText("Cortesia sem cobrança: use o pronto atendimento à vontade."),
    ).toBeInTheDocument();
    expect(screen.queryByRole("radio")).toBeNull();
  });
  it("offers the normal purchase when the courtesy ends", () => {
    mocks.context.mockReturnValue(
      base({
        financial: {
          status: "CANCELADO",
          canConsultPaid: false,
          role: "holder",
          contractId: null,
          coverageUntil: null,
          courtesy: { status: "CONVERTIDA", lastDay: "2026-11-22" },
        },
      }),
    );
    render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    expect(screen.getByText(/Sua cortesia terminou/)).toBeInTheDocument();
    expect(screen.queryByRole("heading", { name: "Plano cancelado" })).toBeNull();
    expect(screen.getByText(/Individual/)).toBeTruthy();
  });
  it("tells the start page that the courtesy ended", () => {
    const onOpenFinance = vi.fn();
    mocks.context.mockReturnValue(
      base({
        financial: {
          status: "CANCELADO",
          canConsultPaid: false,
          role: "holder",
          contractId: null,
          coverageUntil: null,
          courtesy: { status: "ENCERRADA", lastDay: "2026-11-22" },
        },
      }),
    );
    render(
      <PatientPlansPanel
        view="home"
        covered={false}
        onClinicalRefresh={vi.fn()}
        onOpenFinance={onOpenFinance}
      />,
    );
    expect(screen.getByText("Sua cortesia terminou")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Ver planos" }));
    expect(onOpenFinance).toHaveBeenCalledTimes(1);
  });
  it("shows the last paid day, not the exclusive end of coverage", () => {
    mocks.context.mockReturnValue(
      base({
        financial: {
          status: "PAGANTE",
          role: "holder",
          contractId: null,
          // 00:00 São Paulo of 07/11: the patient is covered through 06/11.
          coverageUntil: "2026-11-07T03:00:00Z",
        },
      }),
    );
    render(
      <PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} onOpenFinance={vi.fn()} />,
    );
    expect(screen.getByText("Coberto até 06/11/2026, às 23:59")).toBeInTheDocument();
  });

  it("replaces self-service plan choice while a seller proposal is open", () => {
    render(<PatientPlansPanel covered={false} planChoiceBlocked onClinicalRefresh={vi.fn()} />);
    expect(screen.queryByRole("radio")).toBeNull();
    expect(screen.getByText(/Você recebeu uma proposta do consultor/)).toBeTruthy();
  });
  it("hides covered or dependent patients", () => {
    const { container } = render(<PatientPlansPanel covered onClinicalRefresh={vi.fn()} />);
    expect(container.firstChild).toBeNull();
  });
  it("confirms identity and refetches", async () => {
    const refetch = vi.fn().mockResolvedValue(undefined);
    const mutateAsync = vi.fn().mockResolvedValue({});
    const onClinicalRefresh = vi.fn();
    mocks.context.mockReturnValue({
      ...base(),
      data: { ...base().data, identityRequired: true },
      refetch,
    });
    mocks.confirm.mockReturnValue({ isPending: false, mutateAsync });
    render(<PatientPlansPanel covered={false} onClinicalRefresh={onClinicalRefresh} />);
    fireEvent.change(screen.getByRole("textbox"), { target: { value: "52998224725" } });
    fireEvent.click(screen.getByRole("button", { name: /confirmar cpf/i }));
    await waitFor(() => expect(mutateAsync).toHaveBeenCalledWith("52998224725"));
    expect(refetch).toHaveBeenCalled();
    expect(onClinicalRefresh).toHaveBeenCalledTimes(1);
  });
  it("shows a safe PIX link after CREATED", async () => {
    const mutateAsync = vi.fn().mockResolvedValue({
      status: "CREATED",
      paymentUrl: "https://www.asaas.com/i/abc",
      benefitActivated: false,
    });
    mocks.checkout.mockReturnValue({ isPending: false, mutateAsync });
    render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    fireEvent.click(screen.getByRole("button", { name: /continuar/i }));
    await waitFor(() => expect(screen.getByRole("link", { name: /pagar com pix/i })).toBeTruthy());
  });
  it.each([
    ["patient_plan_existing_coverage", /já tem cobertura ativa/],
    ["patient_plan_existing_contract_review_required", /pedido de plano em andamento/],
    ["unexpected_code", /Tente de novo em alguns minutos/],
  ])("explains the checkout refusal %s", async (code, text) => {
    mocks.checkout.mockReturnValue({
      isPending: false,
      mutateAsync: vi.fn().mockRejectedValue(new Error(code)),
    });
    render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    fireEvent.click(screen.getByRole("button", { name: /continuar/i }));
    expect(await screen.findByText(text)).toBeTruthy();
  });
  it.each([
    ["patient_plan_provider_ambiguous_customer", /mais de um cadastro de pagamento/, true],
    ["patient_plan_provider_rejected", /recusado com os dados do seu cadastro/, true],
    ["patient_plan_provider_unavailable_x", /Não conseguimos gerar o PIX agora/, true],
    ["patient_plan_provider_customer_busy", /Aguarde um minuto/, false],
  ])("a payment refusal %s says what to do instead of looping", async (code, text, support) => {
    mocks.checkout.mockReturnValue({
      isPending: false,
      mutateAsync: vi.fn().mockRejectedValue(new Error(code)),
    });
    render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    fireEvent.click(screen.getByRole("button", { name: /continuar/i }));
    expect(await screen.findByText(text)).toBeTruthy();
    expect(Boolean(screen.queryByRole("link", { name: /WhatsApp/i }))).toBe(support);
  });
  it("resumes an existing contract without a new checkout", async () => {
    const mutateAsync = vi.fn().mockResolvedValue({
      status: "CREATED",
      paymentUrl: "https://asaas.com/i/existing",
      benefitActivated: false,
    });
    mocks.context.mockReturnValue(base({ contracts: [{ contractId: "contract-1" }] }));
    mocks.resume.mockReturnValue({ isPending: false, mutateAsync });
    render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    fireEvent.click(screen.getByRole("button", { name: "Ver o PIX para pagar" }));
    await waitFor(() => expect(mutateAsync).toHaveBeenCalledWith("contract-1"));
    expect(screen.queryByRole("button", { name: /continuar/i })).toBeNull();
    expect(screen.getByRole("link", { name: /pagar com pix/i })).toBeTruthy();
  });
  it("isolates the automatic dependent claim when the authenticated user changes", async () => {
    const claimAsync = vi.fn().mockResolvedValue({ claimed: false });
    mocks.claim.mockReturnValue({ isPending: false, mutateAsync: claimAsync });
    const { rerender } = render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    await waitFor(() => expect(claimAsync).toHaveBeenCalledTimes(1));
    mocks.user.id = "user-2";
    rerender(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    await waitFor(() => expect(claimAsync).toHaveBeenCalledTimes(2));
  });
  it.each([
    "operation_denied",
    "patient_plan_dependent_scope_denied",
    "patient_plan_dependent_conflict",
  ])("does not retry a dependent claim refused with %s on the next mount", async (code) => {
    mocks.user.id = "separate-principal-user-" + code;
    const claimAsync = vi.fn().mockRejectedValue(new Error(code));
    mocks.claim.mockReturnValue({ isPending: false, mutateAsync: claimAsync });
    const first = render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    await waitFor(() => expect(claimAsync).toHaveBeenCalledTimes(1));
    expect(screen.getByText(/Individual/)).toBeTruthy();
    first.unmount();
    render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(claimAsync).toHaveBeenCalledTimes(1);
  });
  it("explains that dependents enter only after the plan payment is confirmed", async () => {
    const assignAsync = vi.fn().mockRejectedValue(new Error("patient_plan_slot_payment_required"));
    mocks.assignSlot.mockReturnValue({ isPending: false, mutateAsync: assignAsync });
    mocks.context.mockReturnValue(
      base({
        financial: {
          status: "ATRASADO",
          role: "holder",
          contractId: "contract-1",
          dependentCapacity: 1,
          dependentSlotsDetail: [],
        },
      }),
    );
    render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    fireEvent.change(screen.getByLabelText("CPF do dependente 1"), {
      target: { value: "11144477735" },
    });
    fireEvent.change(screen.getByLabelText("Celular do dependente 1"), {
      target: { value: "(41) 99234-5678" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Salvar dependente 1" }));
    await waitFor(() =>
      expect(assignAsync).toHaveBeenCalledWith({
        contractId: "contract-1",
        slotNo: 1,
        cpf: "11144477735",
        phone: "41992345678",
      }),
    );
    expect(
      await screen.findByText(/depois que o pagamento do plano for confirmado/),
    ).toBeInTheDocument();
  });
  describe("dependente exige CPF e celular", () => {
    const openSlot = () =>
      mocks.context.mockReturnValue(
        base({
          financial: {
            status: "PAGANTE",
            role: "holder",
            contractId: "contract-1",
            dependentCapacity: 1,
            dependentSlotsDetail: [],
          },
        }),
      );
    it("shows both fields as required, with masks, and keeps the button off until both are valid", () => {
      openSlot();
      render(<PatientPlansPanel covered onClinicalRefresh={vi.fn()} />);
      const cpf = screen.getByLabelText("CPF do dependente 1");
      const phone = screen.getByLabelText("Celular do dependente 1");
      expect(cpf).toBeRequired();
      expect(phone).toBeRequired();
      const save = screen.getByRole("button", { name: "Salvar dependente 1" });
      fireEvent.change(cpf, { target: { value: "11144477735" } });
      expect(cpf).toHaveValue("111.444.777-35");
      expect(save).toBeDisabled();
      fireEvent.change(phone, { target: { value: "41992345678" } });
      expect(phone).toHaveValue("(41) 99234-5678");
      expect(save).toBeEnabled();
      fireEvent.change(phone, { target: { value: "(41) 3234-5678" } });
      expect(save).toBeDisabled();
    });
    it("lets the holder reuse their own phone for a minor", async () => {
      openSlot();
      const assignAsync = vi.fn().mockResolvedValue({
        assigned: true,
        slotNo: 1,
        claimed: false,
        externalEffects: false,
      });
      mocks.assignSlot.mockReturnValue({ isPending: false, mutateAsync: assignAsync });
      render(<PatientPlansPanel covered onClinicalRefresh={vi.fn()} />);
      fireEvent.change(screen.getByLabelText("CPF do dependente 1"), {
        target: { value: "11144477735" },
      });
      fireEvent.change(screen.getByLabelText("Celular do dependente 1"), {
        target: { value: "+55 41 99234-5678" },
      });
      fireEvent.click(screen.getByRole("button", { name: "Salvar dependente 1" }));
      await waitFor(() =>
        expect(assignAsync).toHaveBeenCalledWith({
          contractId: "contract-1",
          slotNo: 1,
          cpf: "11144477735",
          phone: "41992345678",
        }),
      );
    });
    it("says in Portuguese what the database refused about the phone", async () => {
      openSlot();
      const assignAsync = vi.fn().mockRejectedValue(new Error("patient_dependent_phone_invalid"));
      mocks.assignSlot.mockReturnValue({ isPending: false, mutateAsync: assignAsync });
      render(<PatientPlansPanel covered onClinicalRefresh={vi.fn()} />);
      fireEvent.change(screen.getByLabelText("CPF do dependente 1"), {
        target: { value: "11144477735" },
      });
      fireEvent.change(screen.getByLabelText("Celular do dependente 1"), {
        target: { value: "41992345678" },
      });
      fireEvent.click(screen.getByRole("button", { name: "Salvar dependente 1" }));
      expect(await screen.findByText(/Confira o celular do dependente/)).toBeInTheDocument();
    });
  });
  const paidHolder = (status = "PAGANTE") =>
    base({
      financial: {
        status,
        role: "holder",
        contractId: "contract-1",
        dependentCapacity: 1,
        dependentSlotsDetail: [{ slotNo: 1, claimed: true }],
      },
    });
  it("removes an entered dependent only after a confirmation", async () => {
    const removeAsync = vi.fn().mockResolvedValue({ removed: true, swapsLeft: 1 });
    mocks.removeSlot.mockReturnValue({ isPending: false, mutateAsync: removeAsync });
    mocks.context.mockReturnValue(paidHolder());
    mocks.removeContext.mockReturnValue({ data: { enabled: true, externalEffects: false } });
    render(<PatientPlansPanel covered onClinicalRefresh={vi.fn()} />);
    expect(screen.getByText(/até 2 trocas a cada 12 meses/)).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Remover dependente 1" }));
    expect(removeAsync).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole("button", { name: "Confirmar remoção do dependente 1" }));
    await waitFor(() =>
      expect(removeAsync).toHaveBeenCalledWith({ contractId: "contract-1", slotNo: 1 }),
    );
    expect(await screen.findByText(/Dependente removido do plano/)).toBeInTheDocument();
  });
  it("explains the swap limit", async () => {
    const removeAsync = vi.fn().mockRejectedValue(new Error("patient_plan_dependent_swap_limit"));
    mocks.removeSlot.mockReturnValue({ isPending: false, mutateAsync: removeAsync });
    mocks.context.mockReturnValue(paidHolder());
    mocks.removeContext.mockReturnValue({ data: { enabled: true, externalEffects: false } });
    render(<PatientPlansPanel covered onClinicalRefresh={vi.fn()} />);
    fireEvent.click(screen.getByRole("button", { name: "Remover dependente 1" }));
    fireEvent.click(screen.getByRole("button", { name: "Confirmar remoção do dependente 1" }));
    expect(await screen.findByText(/já usou as 2 trocas/)).toBeInTheDocument();
  });
  it("keeps the swap hidden while its flag is off", () => {
    mocks.context.mockReturnValue(paidHolder());
    mocks.removeContext.mockReturnValue({ data: { enabled: false, externalEffects: false } });
    render(<PatientPlansPanel covered onClinicalRefresh={vi.fn()} />);
    expect(screen.queryByRole("button", { name: /Remover dependente/ })).toBeNull();
  });
  it("does not offer a swap while the plan is overdue", () => {
    mocks.removeContext.mockReturnValue({ data: { enabled: true, externalEffects: false } });
    mocks.context.mockReturnValue(paidHolder("ATRASADO"));
    render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    expect(screen.queryByRole("button", { name: /Remover dependente/ })).toBeNull();
  });
  it("retries a claim that failed for a transient reason", async () => {
    mocks.user.id = "transient-user";
    const claimAsync = vi.fn().mockRejectedValue(new Error("patient_request_failed"));
    mocks.claim.mockReturnValue({ isPending: false, mutateAsync: claimAsync });
    const first = render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    await waitFor(() => expect(claimAsync).toHaveBeenCalledTimes(1));
    first.unmount();
    render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    await waitFor(() => expect(claimAsync).toHaveBeenCalledTimes(2));
  });
  it.each([
    ["patient_plan_client_reconciliation_required", /conferência rápida da equipe/],
    ["patient_plan_checkout_gate_off", /pagamento pelo portal está indisponível/],
    ["patient_plan_provider_rejected", /recusado com os dados do seu cadastro/],
  ])("sends a refusal only the team can solve (%s) to WhatsApp", async (code, text) => {
    mocks.checkout.mockReturnValue({
      isPending: false,
      mutateAsync: vi.fn().mockRejectedValue(new Error(code)),
    });
    render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    fireEvent.click(screen.getByRole("button", { name: /continuar/i }));
    expect(await screen.findByText(text)).toBeTruthy();
    expect(screen.getByRole("link", { name: "Falar com a equipe no WhatsApp" })).toBeTruthy();
  });
  it("offers a retry and the team when the plans cannot be read", () => {
    const refetch = vi.fn().mockResolvedValue(undefined);
    mocks.context.mockReturnValue({
      data: undefined,
      isLoading: false,
      isFetching: false,
      error: new Error("financial_context_invalid"),
      refetch,
    });
    render(<PatientPlansPanel covered={false} onClinicalRefresh={vi.fn()} />);
    expect(screen.getByRole("alert")).toHaveTextContent(/Não foi possível conferir os planos/);
    fireEvent.click(screen.getByRole("button", { name: "Tentar novamente" }));
    expect(refetch).toHaveBeenCalled();
    expect(screen.getByRole("link", { name: "Falar com a equipe no WhatsApp" })).toBeTruthy();
  });
  it("names the extra people of Familiar + pessoa adicional and checks the CPF first", () => {
    mocks.context.mockReturnValue(
      base({
        financial: {
          status: "PAGANTE",
          role: "holder",
          contractId: "contract-1",
          planCode: "FAMILY_PLUS_1",
          dependentCapacity: 3,
          dependentSlotsDetail: [
            { slotNo: 1, claimed: true },
            { slotNo: 2, claimed: true },
          ],
        },
      }),
    );
    render(<PatientPlansPanel covered onClinicalRefresh={vi.fn()} />);
    const field = screen.getByLabelText("CPF da pessoa adicional 1");
    fireEvent.change(field, { target: { value: "11144477700" } });
    expect(screen.getByRole("button", { name: "Salvar pessoa adicional 1" })).toBeDisabled();
    fireEvent.change(field, { target: { value: "11144477735" } });
    expect(screen.getByRole("button", { name: "Salvar pessoa adicional 1" })).toBeDisabled();
    fireEvent.change(screen.getByLabelText("Celular da pessoa adicional 1"), {
      target: { value: "41992345678" },
    });
    expect(screen.getByRole("button", { name: "Salvar pessoa adicional 1" })).toBeEnabled();
    expect(screen.getByText(/já incluídos na mensalidade/)).toBeTruthy();
  });
});
