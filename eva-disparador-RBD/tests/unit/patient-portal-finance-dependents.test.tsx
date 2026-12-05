import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

let planContext: any = { data: { identityRequired: false }, isLoading: false, error: null };
let snapshot: any = null;
let accountOnly = false;
let salesProposals: Array<{ status: string }> = [];

vi.mock("@/hooks/usePatientAuth", () => ({
  usePatientCompatibleAuth: () => ({ user: { id: "patient" }, signOut: vi.fn() }),
}));
vi.mock("@/lib/patient-auth-client", () => ({ isPatientBffEnabled: () => true }));
vi.mock("@/components/patient/PatientPlansPanel", () => ({
  default: (props: { view?: string; onOpenFinance?: () => void }) => (
    <div data-testid={`plans-${props.view ?? "finance"}`}>
      {props.onOpenFinance ? (
        <button type="button" onClick={props.onOpenFinance}>
          Ver planos
        </button>
      ) : null}
    </div>
  ),
}));
vi.mock("@/components/patient/PatientFinanceSections", () => ({
  usePatientSalesProposals: () => ({ data: salesProposals }),
  PatientProposalsSection: () => <div data-testid="finance-proposals" />,
  PatientContractsSection: () => <div data-testid="finance-contracts" />,
  PatientInvoicesSection: () => <div data-testid="finance-invoices" />,
  PatientCompanyLivesSection: () => <div data-testid="finance-company-lives" />,
  PatientSupportLink: () => <a href="#whatsapp">Falar com a equipe no WhatsApp</a>,
}));
vi.mock("@/components/patient/PatientAccountPanels", () => ({
  PatientPaymentsPanel: () => <div data-testid="payments-panel" />,
  PatientProfilePanel: () => null,
}));
vi.mock("@/lib/patient-plan-client", () => ({ usePatientPlanContext: () => planContext }));
vi.mock("@/lib/eva/clinic-client", () => ({
  usePrefetchClinicTimes: () => undefined,
  useClientHealthPortal: () => ({
    data: accountOnly
      ? { accountOnly: true, clinicLinkPending: true, readiness: null, snapshot: null }
      : {
          readiness: {
            status: "READY_TO_REQUEST",
            identityPresent: true,
            providerVerified: true,
            trialAvailable: false,
            paidBenefitRecorded: false,
            canRequest: true,
          },
          snapshot,
          product: { code: "MOBIMEDICAL" },
        },
    isLoading: false,
    isFetching: false,
    error: null,
    refetch: vi.fn(async () => ({ error: null })),
  }),
  useClientPaymentPortal: () => ({ data: null }),
  useClientAppointmentRequest: () => ({ mutate: vi.fn(), isPending: false, reset: vi.fn() }),
  useClinicPatientTrialEligibility: () => ({
    data: { eligible: false, trialAvailable: false },
    isLoading: false,
    error: null,
    refetch: vi.fn(),
  }),
  useClinicPatientTrial: () => ({ mutate: vi.fn(), isPending: false, error: null }),
  useClinicPatientPaidPreparation: () => ({ mutate: vi.fn(), isPending: false, error: null }),
  useClinicEmergencySession: () => ({ mutate: vi.fn(), isPending: false, reset: vi.fn() }),
  useClinicCatalog: () => ({ data: [], error: null, isFetching: false }),
  isPatientPortalAccountOnlyState: (value: any) => value?.accountOnly === true,
  isSafeEmergencySessionUrl: () => false,
  clinicOnboardingMessage: () => "",
}));
vi.mock("@/lib/patient-clinic-return", () => ({
  parseClinicReturn: () => null,
  patientPortalRecoveryUrl: () => null,
}));

import ClientHealthPortalPage from "@/pages/ClientHealthPortalPage";

function snapshotFor(accessRole: "HOLDER" | "DEPENDENT") {
  return {
    snapshotClass: "EVA_CLIENT_HEALTH",
    empresaId: "company",
    productId: "product",
    accessRole,
    canViewPayments: accessRole === "HOLDER",
    responsibleClientId: accessRole === "HOLDER" ? "holder" : "other-holder",
    beneficiaryClientId: accessRole === "HOLDER" ? "holder" : "dependent",
    relationships: accessRole === "HOLDER" ? [{ beneficiary_client_id: "dependent" }] : [],
    entitlements: [],
    appointmentRequests: [],
    appointments: [],
  };
}

function renderPortal() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <MemoryRouter>
      <QueryClientProvider client={client}>
        <ClientHealthPortalPage />
      </QueryClientProvider>
    </MemoryRouter>,
  );
}

const tab = (name: string) => screen.queryByRole("button", { name });

afterEach(() => {
  cleanup();
  planContext = { data: { identityRequired: false }, isLoading: false, error: null };
  snapshot = null;
  accountOnly = false;
  salesProposals = [];
});

describe("patient portal Financeiro and Dependentes", () => {
  it("keeps plan purchase out of the start page and opens it in Financeiro", () => {
    snapshot = snapshotFor("HOLDER");
    renderPortal();
    expect(tab("Dependentes")).toBeInTheDocument();
    expect(tab("Família")).not.toBeInTheDocument();
    expect(screen.getByTestId("plans-home")).toBeInTheDocument();
    expect(screen.queryByTestId("plans-finance")).not.toBeInTheDocument();

    fireEvent.click(screen.getByRole("button", { name: "Ver planos" }));
    expect(screen.getByRole("heading", { name: "Meu financeiro" })).toBeInTheDocument();
    expect(screen.getByTestId("plans-finance")).toBeInTheDocument();
    expect(screen.getByTestId("payments-panel")).toBeInTheDocument();
    expect(screen.queryByTestId("plans-home")).not.toBeInTheDocument();
  });

  it("shows the renamed Dependentes tab to holders", () => {
    snapshot = snapshotFor("HOLDER");
    renderPortal();
    fireEvent.click(tab("Dependentes")!);
    expect(screen.getByRole("heading", { name: "Meus dependentes" })).toBeInTheDocument();
    expect(screen.getByText("Dependente 1")).toBeInTheDocument();
  });

  it("hides Dependentes and Financeiro from a clinic dependent and says so", () => {
    snapshot = snapshotFor("DEPENDENT");
    renderPortal();
    expect(screen.getByText("Plano de dependente")).toBeInTheDocument();
    expect(tab("Dependentes")).not.toBeInTheDocument();
    expect(tab("Financeiro")).not.toBeInTheDocument();
    expect(screen.queryByTestId("plans-home")).not.toBeInTheDocument();
  });

  it("hides Financeiro from a native plan dependent", () => {
    accountOnly = true;
    planContext = {
      data: { identityRequired: false, dependent: true, financial: { role: "dependent" } },
      isLoading: false,
      error: null,
    };
    renderPortal();
    expect(screen.getByText("Plano de dependente")).toBeInTheDocument();
    expect(tab("Financeiro")).not.toBeInTheDocument();
    expect(tab("Dependentes")).not.toBeInTheDocument();
  });

  it("does not offer Financeiro before the role is known", () => {
    snapshot = snapshotFor("HOLDER");
    planContext = { data: undefined, isLoading: true, error: null };
    renderPortal();
    expect(tab("Financeiro")).not.toBeInTheDocument();
  });

  it("offers Financeiro to a patient without a clinic link so they can buy a plan", () => {
    accountOnly = true;
    renderPortal();
    fireEvent.click(tab("Financeiro")!);
    expect(screen.getByTestId("plans-finance")).toBeInTheDocument();
    expect(screen.queryByTestId("payments-panel")).not.toBeInTheDocument();
  });
  it("organizes Financeiro as proposals, plan, invoices and payments", () => {
    snapshot = snapshotFor("HOLDER");
    renderPortal();
    fireEvent.click(tab("Financeiro")!);
    const order = [
      "finance-proposals",
      "plans-finance",
      "finance-contracts",
      "finance-invoices",
      "payments-panel",
    ].map((id) => screen.getByTestId(id));
    for (let i = 1; i < order.length; i++)
      expect(
        order[i - 1].compareDocumentPosition(order[i]) & Node.DOCUMENT_POSITION_FOLLOWING,
      ).toBeTruthy();
    expect(screen.getByRole("heading", { name: "Meu plano" })).toBeInTheDocument();
    expect(screen.getByRole("heading", { name: "Pagamentos" })).toBeInTheDocument();
  });

  it("sends a patient with an open seller proposal from the start page to Financeiro", () => {
    snapshot = snapshotFor("HOLDER");
    salesProposals = [{ status: "SENT" }];
    renderPortal();
    fireEvent.click(screen.getByRole("button", { name: "Ver proposta" }));
    expect(screen.getByRole("heading", { name: "Meu financeiro" })).toBeInTheDocument();
  });
});
