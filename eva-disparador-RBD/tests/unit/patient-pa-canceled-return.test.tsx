import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

const emergencyMutate = vi.fn();
let returnNotice: { kind: string; title: string; message: string } | null = null;
let sessionStatus: string | null = "ACTIVE";

vi.mock("@/hooks/usePatientAuth", () => ({
  usePatientCompatibleAuth: () => ({ user: { id: "patient" }, signOut: vi.fn() }),
}));
vi.mock("@/lib/patient-auth-client", () => ({ isPatientBffEnabled: () => false }));
vi.mock("@/components/patient/PatientPlansPanel", () => ({ default: () => null }));
vi.mock("@/lib/patient-plan-client", () => ({
  usePatientPlanContext: () => ({ data: undefined, isLoading: false, error: null }),
}));
vi.mock("@/lib/eva/clinic-client", () => ({
  usePrefetchClinicTimes: () => undefined,
  useClientHealthPortal: () => ({
    data: {
      readiness: {
        status: "READY_TO_REQUEST",
        identityPresent: true,
        providerVerified: true,
        trialAvailable: false,
        paidBenefitRecorded: false,
        sessionStatus,
        canRequest: true,
      },
      snapshot: {
        snapshotClass: "EVA_CLIENT_HEALTH",
        empresaId: "company",
        productId: "product",
        accessRole: "HOLDER",
        canViewPayments: true,
        responsibleClientId: "holder",
        beneficiaryClientId: "holder",
        relationships: [],
        entitlements: [],
        appointmentRequests: [],
        appointments: [],
      },
      product: { code: "MOBIMEDICAL" },
    },
    isLoading: false,
    isFetching: false,
    error: null,
    refetch: vi.fn(async () => ({ error: null })),
  }),
  useClientPaymentPortal: () => ({ data: null }),
  useClientAppointmentRequest: () => ({ mutate: vi.fn(), isPending: false, reset: vi.fn() }),
  useClinicPatientTrialEligibility: () => ({ data: null, isLoading: false, error: null }),
  useClinicPatientTrial: () => ({ mutate: vi.fn(), isPending: false, error: null }),
  useClinicPatientPaidPreparation: () => ({ mutate: vi.fn(), isPending: false, error: null }),
  useClinicEmergencySession: () => ({
    mutate: emergencyMutate,
    isPending: false,
    reset: vi.fn(),
    data: null,
  }),
  useClinicCatalog: () => ({ data: [], error: null, isFetching: false }),
  isPatientPortalAccountOnlyState: () => false,
  isSafeEmergencySessionUrl: () => false,
  clinicOnboardingMessage: () => "",
}));
vi.mock("@/lib/patient-clinic-return", () => ({
  parseClinicReturn: () => returnNotice,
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

const canceled = {
  kind: "canceled",
  title: "Retorno do atendimento",
  message: "O serviço de atendimento informou que esta consulta foi cancelada.",
};

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
  returnNotice = null;
  sessionStatus = "ACTIVE";
});

describe("PA video visit canceled by the provider", () => {
  it("offers a new visit instead of reopening the canceled link", () => {
    returnNotice = canceled;
    renderPortal();
    const buttons = screen.getAllByRole("button", { name: /Solicitar novo atendimento/ });
    // One in the notice, one as the main PA button.
    expect(buttons).toHaveLength(2);
    expect(screen.queryByRole("button", { name: /Continuar pronto atendimento/ })).toBeNull();
    fireEvent.click(buttons[0]);
    expect(emergencyMutate).toHaveBeenCalledTimes(1);
    expect(emergencyMutate.mock.calls[0][0]).toMatchObject({
      empresaId: "company",
      productId: "product",
      beneficiaryClientId: "holder",
    });
  });

  it("keeps the continue label without a canceled return", () => {
    renderPortal();
    expect(screen.getByRole("button", { name: /Continuar pronto atendimento/ })).toBeTruthy();
    expect(screen.queryByRole("button", { name: /Solicitar novo atendimento/ })).toBeNull();
  });

  it("shows only the notice when no old session is left", () => {
    returnNotice = canceled;
    sessionStatus = null;
    renderPortal();
    expect(screen.getByText(/consulta foi cancelada/)).toBeTruthy();
    expect(screen.queryByRole("button", { name: /Solicitar novo atendimento/ })).toBeNull();
  });
});
