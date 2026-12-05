import { cleanup, render, screen } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import { FREE_VISIT_USED_MESSAGE, isFreeVisitRefusal } from "@/lib/eva/clinic-free-visit";

// F50-C: after the free visit (degustação) the portal offers the plans, never the free visit
// again and never a generic error.
let eligibility: any = { eligible: true, trialAvailable: true };
let trialError: unknown = null;
let planContext: any = { data: { identityRequired: false }, isLoading: false, error: null };
let accountOnly = true;
let readiness: any = { trialAvailable: true, paidBenefitRecorded: false, canRequest: true };
let catalog: any = { data: undefined, error: null, isFetching: false };

vi.mock("@/hooks/usePatientAuth", () => ({
  usePatientCompatibleAuth: () => ({ user: { id: "patient" }, signOut: vi.fn() }),
}));
vi.mock("@/lib/patient-auth-client", () => ({ isPatientBffEnabled: () => true }));
vi.mock("@/components/patient/PatientPlansPanel", () => ({
  default: ({ view = "finance" }: { view?: string }) => (
    <div data-testid="patient-plans-panel" data-view={view} />
  ),
}));
vi.mock("@/lib/patient-plan-client", () => ({ usePatientPlanContext: () => planContext }));
vi.mock("@/lib/eva/clinic-client", () => ({
  usePrefetchClinicTimes: () => undefined,
  useClientHealthPortal: () => ({
    data: accountOnly
      ? { accountOnly: true, clinicLinkPending: true, readiness: null, snapshot: null }
      : { readiness, snapshot: null },
    isLoading: false,
    isFetching: false,
    error: null,
    refetch: vi.fn(async () => ({ error: null })),
  }),
  useClientPaymentPortal: () => ({ data: null }),
  useClientAppointmentRequest: () => ({ mutate: vi.fn(), isPending: false, reset: vi.fn() }),
  useClinicPatientTrialEligibility: () => ({
    data: eligibility,
    isLoading: false,
    error: null,
    refetch: vi.fn(),
  }),
  useClinicPatientTrial: () => ({ mutate: vi.fn(), isPending: false, error: trialError }),
  useClinicPatientPaidPreparation: () => ({ mutate: vi.fn(), isPending: false, error: null }),
  useClinicEmergencySession: () => ({
    mutate: vi.fn(),
    isPending: false,
    reset: vi.fn(),
    error: null,
    data: null,
  }),
  useClinicCatalog: () => catalog,
  isPatientPortalAccountOnlyState: (value: any) => value?.accountOnly === true,
  isSafeEmergencySessionUrl: () => false,
  clinicOnboardingMessage: () => "",
  parseClinicReturn: () => null,
  patientPortalRecoveryUrl: () => null,
}));
vi.mock("@/lib/patient-clinic-return", () => ({
  parseClinicReturn: () => null,
  patientPortalRecoveryUrl: () => null,
}));

import ClientHealthPortalPage from "@/pages/ClientHealthPortalPage";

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

const endedTrial = {
  data: {
    identityRequired: false,
    financial: {
      status: "CANCELADO",
      canConsultPaid: false,
      coverageUntil: null,
      trial: {
        status: "ENCERRADA",
        kind: "CONSULTA",
        lastDay: "2026-11-27",
        consultationsLeft: null,
      },
    },
  },
  isLoading: false,
  error: null,
};

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
  eligibility = { eligible: true, trialAvailable: true };
  trialError = null;
  planContext = { data: { identityRequired: false }, isLoading: false, error: null };
  accountOnly = true;
  readiness = { trialAvailable: true, paidBenefitRecorded: false, canRequest: true };
  catalog = { data: undefined, error: null, isFetching: false };
});

describe("free visit already used", () => {
  it("reads only the server's free-visit refusal as 'already used'", () => {
    expect(isFreeVisitRefusal(new Error("patient_clinic_trial_unavailable"))).toBe(true);
    expect(isFreeVisitRefusal(new Error("patient_clinic_trial_denied"))).toBe(false);
    expect(isFreeVisitRefusal(null)).toBe(false);
  });

  it("swaps the free visit for the plans when the server refuses it (flag off)", async () => {
    trialError = new Error("patient_clinic_trial_unavailable");
    renderPortal();
    expect(await screen.findByText(FREE_VISIT_USED_MESSAGE)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Fazer primeira consulta gratuita" })).toBeNull();
    expect(screen.queryByText(/Não foi possível preparar sua consulta gratuita/)).toBeNull();
    expect(screen.getByTestId("patient-plans-panel")).toHaveAttribute("data-view", "finance");
  });

  it("shows the plans on the start page after a refusal, not the free visit", async () => {
    accountOnly = false;
    trialError = new Error("patient_clinic_trial_unavailable");
    renderPortal();
    expect(await screen.findByTestId("patient-free-visit-used")).toHaveTextContent(
      FREE_VISIT_USED_MESSAGE,
    );
    expect(screen.queryByText("Uma consulta gratuita")).toBeNull();
    expect(screen.getByTestId("patient-plans-panel")).toHaveAttribute("data-view", "finance");
  });

  it("does not offer the free visit again once the degustação ended (server flag on)", async () => {
    eligibility = { eligible: false, trialAvailable: false };
    planContext = endedTrial;
    renderPortal();
    expect(await screen.findByText(FREE_VISIT_USED_MESSAGE)).toBeInTheDocument();
    expect(screen.queryByText("Sua primeira consulta gratuita está disponível.")).toBeNull();
    expect(screen.getByTestId("patient-plans-panel")).toBeInTheDocument();
  });

  it("keeps a holder with an active plan away from the free-visit offer", async () => {
    planContext = {
      data: {
        identityRequired: false,
        financial: {
          status: "PAGANTE",
          canConsultPaid: true,
          coverageUntil: new Date(Date.now() + 86_400_000).toISOString(),
          trial: null,
        },
      },
      isLoading: false,
      error: null,
    };
    renderPortal();
    expect(
      await screen.findByText(
        "Seu plano está ativo. Toque no botão para falar com um médico por vídeo.",
      ),
    ).toBeInTheDocument();
    expect(screen.queryByText("Sua primeira consulta gratuita está disponível.")).toBeNull();
    expect(screen.queryByText(FREE_VISIT_USED_MESSAGE)).toBeNull();
  });

  it("keeps today's free visit when nothing says it was used", async () => {
    renderPortal();
    expect(
      await screen.findByRole("button", { name: "Fazer primeira consulta gratuita" }),
    ).toBeInTheDocument();
    expect(screen.queryByText(FREE_VISIT_USED_MESSAGE)).toBeNull();
  });
});
