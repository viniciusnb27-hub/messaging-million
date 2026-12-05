import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

const HOLDER = "11111111-1111-4111-8111-111111111111";
const COVERED = "22222222-2222-4222-8222-222222222222";
const UNCOVERED = "33333333-3333-4333-8333-333333333333";
let deniedMessage = "operation_denied";

vi.mock("@/hooks/usePatientAuth", () => ({
  usePatientCompatibleAuth: () => ({ user: { id: "patient" }, signOut: vi.fn() }),
}));
vi.mock("@/lib/patient-auth-client", () => ({ isPatientBffEnabled: () => true }));
vi.mock("@/components/patient/PatientPlansPanel", () => ({ default: () => null }));
vi.mock("@/lib/patient-plan-client", () => ({
  usePatientPlanContext: () => ({
    data: {
      financial: {
        status: "PAGANTE",
        canConsultPaid: true,
        coverageUntil: "2099-12-31T00:00:00.000Z",
      },
    },
    isLoading: false,
    error: null,
  }),
}));
vi.mock("@/lib/eva/clinic-client", () => ({
  usePrefetchClinicTimes: () => undefined,
  isClinicCoverageDenied: (error: unknown) =>
    error instanceof Error && /operation_denied|clinical access denied/i.test(error.message),
  useClientHealthPortal: (beneficiary: string | null) => {
    const denied = beneficiary === UNCOVERED;
    return {
      data: denied
        ? undefined
        : {
            readiness: {
              identityPresent: true,
              providerVerified: true,
              paidBenefitRecorded: true,
              trialAvailable: false,
              canRequest: true,
              sessionStatus: "INACTIVE",
            },
            snapshot: {
              snapshotClass: "EVA_CLIENT_HEALTH",
              empresaId: "e",
              productId: "p",
              accessRole: "HOLDER",
              canViewPayments: true,
              responsibleClientId: HOLDER,
              beneficiaryClientId: beneficiary ?? HOLDER,
              relationships: [
                { beneficiary_client_id: COVERED },
                { beneficiary_client_id: UNCOVERED },
              ],
              entitlements: [],
              appointmentRequests: [],
              appointments: [],
            },
            product: { code: "MOBIMEDICAL" },
          },
      isLoading: false,
      isFetching: false,
      error: denied ? new Error(deniedMessage) : null,
      refetch: () => Promise.resolve({ error: null }),
    };
  },
  useClientPaymentPortal: () => ({ data: null }),
  useClientAppointmentRequest: () => ({ mutate: vi.fn(), isPending: false, reset: vi.fn() }),
  useClinicPatientTrialEligibility: () => ({ data: { eligible: false, trialAvailable: false } }),
  useClinicPatientTrial: () => ({ mutate: vi.fn(), isPending: false, error: null }),
  useClinicPatientPaidPreparation: () => ({ mutate: vi.fn(), isPending: false, error: null }),
  useClinicEmergencySession: () => ({
    mutate: vi.fn(),
    isPending: false,
    reset: vi.fn(),
    data: null,
    error: null,
  }),
  useClinicCatalog: () => ({ data: [], error: null, isFetching: false }),
  isPatientPortalAccountOnlyState: () => false,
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
  return render(
    <MemoryRouter>
      <QueryClientProvider
        client={new QueryClient({ defaultOptions: { queries: { retry: false } } })}
      >
        <ClientHealthPortalPage />
      </QueryClientProvider>
    </MemoryRouter>,
  );
}

afterEach(() => {
  cleanup();
  window.localStorage.clear();
  deniedMessage = "operation_denied";
});

describe("portal: dependentes cobertos", () => {
  it("tira da escolha quem o plano não cobre e explica sem mostrar erro", async () => {
    renderPortal();
    const who = screen.getByRole("group", { name: "Quem vai ser atendido?" });
    expect(who.textContent).toContain("Dependente 1");
    expect(who.textContent).toContain("Dependente 2");

    fireEvent.click(screen.getByRole("button", { name: "Dependente 2" }));

    await waitFor(() =>
      expect(screen.getByText("Esta pessoa não está coberta pelo seu plano atual.")).toBeTruthy(),
    );
    const after = screen.getByRole("group", { name: "Quem vai ser atendido?" });
    expect(after.textContent).toContain("Dependente 1");
    expect(after.textContent).not.toContain("Dependente 2");
    expect(screen.queryByText(/Não foi possível conferir seu acesso clínico/)).toBeNull();
  });

  it("mantém a pessoa descoberta na lista da família, sem botão", async () => {
    renderPortal();
    fireEvent.click(screen.getByRole("button", { name: "Dependente 2" }));
    await waitFor(() => expect(screen.queryByText(/Esta pessoa não está coberta/)).toBeTruthy());
    fireEvent.click(screen.getByRole("button", { name: /Dependentes/ }));
    const list = document.querySelector(".patient-family-list") as HTMLElement;
    expect(list.textContent).toContain("Dependente 2");
    expect(list.querySelectorAll("button")).toHaveLength(2);
    expect(list.querySelector('[aria-disabled="true"]')?.textContent).toContain(
      "Esta pessoa não está coberta pelo seu plano atual.",
    );
  });
});
