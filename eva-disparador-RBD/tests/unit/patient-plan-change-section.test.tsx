import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import PatientPlanChangeSection from "../../src/components/patient/PatientPlanChangeSection";

const mocks = vi.hoisted(() => ({
  context: vi.fn(),
  request: vi.fn(),
  cancel: vi.fn(),
}));
vi.mock("@/lib/patient-plan-client", () => ({
  usePatientPlanChangeContext: () => mocks.context(),
  usePatientPlanChangeRequest: () => mocks.request(),
  usePatientPlanChangeCancel: () => mocks.cancel(),
}));

const enabled = (extra = {}) => ({
  data: {
    enabled: true,
    currentPlanCode: "DUAL",
    effectiveOn: "2026-11-22",
    fidelityEndsOn: "2027-10-22",
    options: [
      {
        planCode: "INDIVIDUAL",
        amountCents: 3990,
        totalLives: 1,
        allowed: false,
        reason: "FIDELITY_DOWNGRADE",
      },
      {
        planCode: "DUAL",
        amountCents: 5990,
        totalLives: 2,
        allowed: false,
        reason: "CURRENT_PLAN",
      },
      { planCode: "FAMILY", amountCents: 8990, totalLives: 3, allowed: true, reason: null },
    ],
    pending: null,
    externalEffects: false,
    ...extra,
  },
});

describe("PatientPlanChangeSection", () => {
  beforeEach(() => {
    mocks.request.mockReturnValue({ isPending: false, mutateAsync: vi.fn() });
    mocks.cancel.mockReturnValue({ isPending: false, mutateAsync: vi.fn() });
  });
  afterEach(() => {
    cleanup();
    vi.clearAllMocks();
  });
  it("keeps the talk-to-the-team text while the owner keeps it off", () => {
    mocks.context.mockReturnValue({ data: { enabled: false, externalEffects: false } });
    render(<PatientPlanChangeSection contractId="contract-1" />);
    expect(screen.getByText(/fale com a equipe MobiMedical/)).toBeInTheDocument();
    expect(screen.queryByRole("button")).toBeNull();
  });
  it("offers the upgrade, explains the blocked downgrade and hides the current plan", async () => {
    const requestAsync = vi.fn().mockResolvedValue({ requested: true });
    mocks.request.mockReturnValue({ isPending: false, mutateAsync: requestAsync });
    mocks.context.mockReturnValue(enabled());
    render(<PatientPlanChangeSection contractId="contract-1" />);
    expect(screen.getByText(/em 22\/11\/2026/)).toBeInTheDocument();
    expect(screen.getByText(/depois dos 12 meses de fidelidade/)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: /titular \+ 1 dependente/ })).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: /Mudar para Plano titular \+ até 2/ }));
    await waitFor(() => expect(requestAsync).toHaveBeenCalledWith("FAMILY"));
    expect(await screen.findByText(/Pedido registrado/)).toBeInTheDocument();
  });
  it("shows a pending change and lets the holder cancel it", async () => {
    const cancelAsync = vi.fn().mockResolvedValue({ cancelled: true });
    mocks.cancel.mockReturnValue({ isPending: false, mutateAsync: cancelAsync });
    mocks.context.mockReturnValue(
      enabled({ pending: { toPlanCode: "FAMILY", amountCents: 8990, effectiveOn: "2026-11-22" } }),
    );
    render(<PatientPlanChangeSection contractId="contract-1" />);
    expect(screen.getByText(/a partir de 22\/11\/2026/)).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Cancelar mudança" }));
    await waitFor(() => expect(cancelAsync).toHaveBeenCalled());
    expect(await screen.findByText(/Seu plano continua o mesmo/)).toBeInTheDocument();
  });
});
