import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import PatientPlanUpgradeSection from "../../src/components/patient/PatientPlanUpgradeSection";

const mocks = vi.hoisted(() => ({
  context: vi.fn(),
  upgrade: vi.fn(),
}));
vi.mock("@/lib/patient-plan-client", () => ({
  isSafePatientPaymentUrl: (v: unknown) =>
    typeof v === "string" && /^https:\/\/(www\.)?asaas\.com\//.test(v),
  usePatientPlanUpgradeContext: () => mocks.context(),
  usePatientPlanUpgrade: () => mocks.upgrade(),
}));

const enabled = (extra = {}) => ({
  data: {
    enabled: true,
    currentPlanCode: "DUAL",
    currentTotalLives: 2,
    currentMonthlyCents: 5990,
    today: "2026-11-16",
    cycleEnd: "2026-12-01",
    options: [
      {
        planCode: "FAMILY",
        totalLives: 3,
        monthlyCents: 8990,
        prorataCents: 1500,
        allowed: true,
        reason: null,
      },
      {
        planCode: "FAMILY_PLUS_1",
        totalLives: 4,
        monthlyCents: 10890,
        prorataCents: 2450,
        allowed: true,
        reason: null,
      },
    ],
    pending: null,
    externalEffects: false,
    ...extra,
  },
});

describe("PatientPlanUpgradeSection", () => {
  afterEach(() => {
    cleanup();
    vi.clearAllMocks();
  });

  it("shows nothing while the owner keeps it off", () => {
    mocks.context.mockReturnValue({ data: { enabled: false, externalEffects: false } });
    mocks.upgrade.mockReturnValue({ isPending: false, mutateAsync: vi.fn() });
    const { container } = render(<PatientPlanUpgradeSection contractId="contract-1" />);
    expect(container).toBeEmptyDOMElement();
  });

  it("simulates the extra lives: prorated value now and the new monthly", () => {
    mocks.context.mockReturnValue(enabled());
    mocks.upgrade.mockReturnValue({ isPending: false, mutateAsync: vi.fn() });
    render(<PatientPlanUpgradeSection contractId="contract-1" />);
    expect(screen.getByText(/Pague agora R\$\s15,00/)).toBeInTheDocument();
    expect(screen.getByText(/até 01\/12\/2026/)).toBeInTheDocument();
    expect(screen.getByText(/R\$\s89,90 por mês/)).toBeInTheDocument();
    fireEvent.change(screen.getByRole("combobox"), { target: { value: "2" } });
    expect(screen.getByText(/Pague agora R\$\s24,50/)).toBeInTheDocument();
    expect(screen.getByText(/R\$\s108,90 por mês/)).toBeInTheDocument();
  });

  it("confirms with the value shown and shows the PIX", async () => {
    mocks.context.mockReturnValue(enabled());
    const mutateAsync = vi.fn().mockResolvedValue({
      status: "CREATED",
      upgradeId: "upgrade-1",
      prorataCents: 1500,
      paymentUrl: "https://www.asaas.com/i/upgrade",
      pix: null,
      benefitActivated: false,
    });
    mocks.upgrade.mockReturnValue({ isPending: false, mutateAsync });
    render(<PatientPlanUpgradeSection contractId="contract-1" />);
    fireEvent.click(screen.getByRole("button", { name: /Confirmar e gerar PIX/ }));
    await waitFor(() =>
      expect(mutateAsync).toHaveBeenCalledWith({ planCode: "FAMILY", expectedProrataCents: 1500 }),
    );
    expect(await screen.findByText(/Pague o PIX para abrir as vagas novas/)).toBeInTheDocument();
  });

  it("explains a changed value", async () => {
    mocks.context.mockReturnValue(enabled());
    mocks.upgrade.mockReturnValue({
      isPending: false,
      mutateAsync: vi.fn().mockRejectedValue(new Error("patient_plan_upgrade_quote_changed")),
    });
    render(<PatientPlanUpgradeSection contractId="contract-1" />);
    fireEvent.click(screen.getByRole("button", { name: /Confirmar e gerar PIX/ }));
    expect(await screen.findByText(/O valor mudou/)).toBeInTheDocument();
  });

  it("keeps a pending upgrade until its PIX is paid", () => {
    mocks.context.mockReturnValue(
      enabled({
        pending: {
          upgradeId: "upgrade-1",
          toPlanCode: "FAMILY",
          prorataCents: 1500,
          monthlyCents: 8990,
          dueDate: "2026-11-16",
          cycleEnd: "2026-12-01",
          paymentUrl: "https://www.asaas.com/i/upgrade",
        },
      }),
    );
    mocks.upgrade.mockReturnValue({ isPending: false, mutateAsync: vi.fn() });
    render(<PatientPlanUpgradeSection contractId="contract-1" />);
    expect(screen.getByText(/esperando o PIX de R\$\s15,00/)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: /Confirmar/ })).toBeNull();
  });
});
