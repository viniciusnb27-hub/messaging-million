import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import PatientPlanAnnualSection from "../../src/components/patient/PatientPlanAnnualSection";

const mocks = vi.hoisted(() => ({
  context: vi.fn(),
  annual: vi.fn(),
}));
vi.mock("@/lib/patient-plan-client", () => ({
  isSafePatientPaymentUrl: (v: unknown) =>
    typeof v === "string" && /^https:\/\/(www\.)?asaas\.com\//.test(v),
  usePatientPlanAnnualContext: () => mocks.context(),
  usePatientPlanAnnual: () => mocks.annual(),
}));

const option = (extra = {}) => ({
  planCode: "DUAL",
  kind: "RENEWAL",
  totalLives: 2,
  monthlyCents: 5990,
  annualCents: 57504,
  savingsCents: 14376,
  prorataCents: 0,
  totalCents: 57504,
  blockStart: "2026-11-24",
  blockEnd: "2027-11-24",
  allowed: true,
  reason: null,
  ...extra,
});
const enabled = (extra = {}) => ({
  data: {
    enabled: true,
    currentPlanCode: "DUAL",
    today: "2026-10-24",
    options: [
      option(),
      option({
        planCode: "FAMILY",
        totalLives: 3,
        monthlyCents: 8990,
        annualCents: 86304,
        savingsCents: 21576,
        prorataCents: 3000,
        totalCents: 89304,
      }),
    ],
    pending: null,
    externalEffects: false,
    ...extra,
  },
});

describe("PatientPlanAnnualSection", () => {
  afterEach(() => {
    cleanup();
    vi.clearAllMocks();
  });

  it("shows nothing while the owner keeps it off", () => {
    mocks.context.mockReturnValue({ data: { enabled: false, externalEffects: false } });
    mocks.annual.mockReturnValue({ isPending: false, mutateAsync: vi.fn() });
    const { container } = render(<PatientPlanAnnualSection contractId="contract-1" />);
    expect(container).toBeEmptyDOMElement();
  });

  it("shows the year price, the savings and the prorated part of a bigger plan", () => {
    mocks.context.mockReturnValue(enabled());
    mocks.annual.mockReturnValue({ isPending: false, mutateAsync: vi.fn() });
    render(<PatientPlanAnnualSection contractId="contract-1" />);
    expect(screen.getByText(/20% de desconto/)).toBeInTheDocument();
    expect(screen.getByText(/Duplo: R\$\s575,04\. Você economiza R\$\s143,76/)).toBeInTheDocument();
    expect(
      screen.getByText(/R\$\s863,04 do ano \+ R\$\s30,00 da diferença deste mês/),
    ).toBeInTheDocument();
    expect(screen.getAllByText(/de 24\/11\/2026 a 24\/11\/2027/)).toHaveLength(2);
  });

  it("confirms with the value shown", async () => {
    mocks.context.mockReturnValue(enabled());
    const mutateAsync = vi.fn().mockResolvedValue({
      status: "CREATED",
      annualId: "annual-1",
      totalCents: 57504,
      paymentUrl: "https://www.asaas.com/i/annual",
      pix: null,
      benefitActivated: false,
    });
    mocks.annual.mockReturnValue({ isPending: false, mutateAsync });
    render(<PatientPlanAnnualSection contractId="contract-1" />);
    fireEvent.click(screen.getByRole("button", { name: "Pagar o ano Duplo" }));
    await waitFor(() =>
      expect(mutateAsync).toHaveBeenCalledWith({ planCode: "DUAL", expectedTotalCents: 57504 }),
    );
    expect(await screen.findByText(/garantir os 12 meses/)).toBeInTheDocument();
  });

  it("keeps a pending annual until its PIX is paid", () => {
    mocks.context.mockReturnValue(
      enabled({
        pending: {
          annualId: "annual-1",
          kind: "RENEWAL",
          toPlanCode: "DUAL",
          totalCents: 57504,
          blockStart: "2026-11-24",
          blockEnd: "2027-11-24",
          paymentUrl: "https://www.asaas.com/i/annual",
        },
      }),
    );
    mocks.annual.mockReturnValue({ isPending: false, mutateAsync: vi.fn() });
    render(<PatientPlanAnnualSection contractId="contract-1" />);
    expect(screen.getByText(/esperando o PIX de R\$\s575,04/)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: /Pagar o ano/ })).toBeNull();
  });
});
