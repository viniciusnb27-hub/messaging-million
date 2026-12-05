import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter, Route, Routes, useLocation } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

const paidMutate = vi.fn();
const emergencyMutate = vi.fn();
let user: any = { id: "patient" };
let paidStatus: "PAGANTE" | "PENDENTE" = "PAGANTE";
let accountOnly = false;
let emergencyError: unknown = null;

vi.mock("@/hooks/usePatientAuth", () => ({
  usePatientCompatibleAuth: () => ({ user, signOut: vi.fn() }),
}));
vi.mock("@/lib/patient-auth-client", () => ({ isPatientBffEnabled: () => true }));
vi.mock("@/components/patient/PatientPlansPanel", () => ({ default: () => null }));
vi.mock("@/lib/patient-plan-client", () => ({
  usePatientPlanContext: () => ({
    data: {
      financial: {
        status: paidStatus,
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
  useClientHealthPortal: () => ({
    data: accountOnly
      ? { accountOnly: true, clinicLinkPending: true }
      : {
          readiness: {
            identityPresent: true,
            providerVerified: false,
            paidBenefitRecorded: false,
            trialAvailable: false,
            canRequest: true,
            sessionStatus: "INACTIVE",
          },
          snapshot: null,
          product: { code: "MOBIMEDICAL" },
        },
    isLoading: false,
    isFetching: false,
    error: null,
    refetch: vi.fn(),
  }),
  useClientPaymentPortal: () => ({ data: null }),
  useClientAppointmentRequest: () => ({ mutate: vi.fn(), isPending: false, reset: vi.fn() }),
  useClinicPatientTrialEligibility: () => ({ data: { eligible: false, trialAvailable: false } }),
  useClinicPatientTrial: () => ({ mutate: vi.fn(), isPending: false, error: null }),
  useClinicPatientPaidPreparation: () => ({ mutate: paidMutate, isPending: false, error: null }),
  useClinicEmergencySession: () => ({
    mutate: emergencyMutate,
    isPending: false,
    reset: vi.fn(),
    data: null,
    error: emergencyError,
  }),
  useClinicCatalog: () => ({ data: [], error: null, isFetching: false }),
  isPatientPortalAccountOnlyState: (value: any) => value?.accountOnly === true,
  isSafeEmergencySessionUrl: (value: unknown) =>
    typeof value === "string" && value.startsWith("https://"),
  clinicOnboardingMessage: () => "",
  parseClinicReturn: () => null,
  patientPortalRecoveryUrl: () => null,
}));
vi.mock("@/lib/patient-clinic-return", () => ({
  parseClinicReturn: () => null,
  patientPortalRecoveryUrl: () => null,
}));

import ClientHealthPortalPage from "@/pages/ClientHealthPortalPage";

function portalTree(state?: unknown) {
  return (
    <MemoryRouter initialEntries={[{ pathname: "/cliente/saude", state }]}>
      <QueryClientProvider client={queryClient}>
        <Routes>
          <Route
            path="/cliente/saude"
            element={
              <>
                <ClientHealthPortalPage />
                <RouterStateProbe />
              </>
            }
          />
        </Routes>
      </QueryClientProvider>
    </MemoryRouter>
  );
}
const queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } });
function renderPortal(state?: unknown) {
  return render(portalTree(state));
}
function RouterStateProbe() {
  const location = useLocation();
  return <output data-testid="router-state">{JSON.stringify(location.state ?? null)}</output>;
}

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
  // An accepted paid consent is remembered per patient on this browser.
  window.localStorage.clear();
  user = { id: "patient" };
  paidStatus = "PAGANTE";
  accountOnly = false;
  emergencyError = null;
});

describe("paid patient portal runtime", () => {
  const prepared = {
    syncId: "11111111-1111-4111-8111-111111111111",
    status: "READY",
    empresaId: "22222222-2222-4222-8222-222222222222",
    productId: "33333333-3333-4333-8333-333333333333",
    clientId: "44444444-4444-4444-8444-444444444444",
    financialVersion: "a".repeat(64),
    externalEffects: false,
  };

  it("treats the start tap as consent and quotes it before paid preparation", () => {
    renderPortal();
    const button = screen.getByTestId("patient-emergency-start");
    expect(screen.queryByRole("checkbox")).toBeNull();
    expect(button).toBeEnabled();
    expect(button).toHaveAccessibleDescription(
      /Ao iniciar, você autoriza: “Autorizo compartilhar minha identidade clínica para preparar meu pronto atendimento.”/,
    );
    expect(paidMutate).not.toHaveBeenCalled();
    fireEvent.click(button);
    expect(paidMutate).toHaveBeenCalledTimes(1);
    expect(button).toHaveAccessibleDescription(/Você autorizou: “Autorizo compartilhar/);
  });

  it("offers paid pronto atendimento in account-only state with consent by action", () => {
    accountOnly = true;
    renderPortal();
    expect(screen.getByRole("heading", { name: "Seu acesso está pronto" })).toBeInTheDocument();
    expect(screen.queryByRole("checkbox")).toBeNull();
    expect(screen.getByTestId("patient-emergency-start")).toHaveAccessibleDescription(
      /Ao iniciar, você autoriza: “Autorizo compartilhar minha identidade clínica/,
    );
    expect(paidMutate).not.toHaveBeenCalled();
    fireEvent.click(screen.getByTestId("patient-emergency-start"));
    expect(paidMutate).toHaveBeenCalledTimes(1);
  });

  it("prepares paid access and forwards the financial provisioning id", () => {
    renderPortal();
    fireEvent.click(screen.getByTestId("patient-emergency-start"));
    expect(paidMutate).toHaveBeenCalledTimes(1);
    act(() => paidMutate.mock.calls[0][1].onSuccess(prepared));
    expect(emergencyMutate).toHaveBeenCalledWith(
      expect.objectContaining({ financialProvisioningId: prepared.syncId }),
      expect.any(Object),
    );
  });

  it("reconciles an unknown preparation and does not open while in progress", () => {
    renderPortal();
    fireEvent.click(screen.getByTestId("patient-emergency-start"));
    act(() => paidMutate.mock.calls[0][1].onSuccess({ ...prepared, status: "UNKNOWN" }));
    expect(emergencyMutate.mock.calls[0][0]).toMatchObject({ reconcileFinancial: true });

    cleanup();
    vi.clearAllMocks();
    window.localStorage.clear();
    renderPortal();
    fireEvent.click(screen.getByTestId("patient-emergency-start"));
    act(() => paidMutate.mock.calls[0][1].onSuccess({ ...prepared, status: "IN_PROGRESS" }));
    expect(emergencyMutate).not.toHaveBeenCalled();
  });

  it("ignores a late paid callback after unmount", () => {
    const view = renderPortal();
    fireEvent.click(screen.getByTestId("patient-emergency-start"));
    view.unmount();
    act(() => paidMutate.mock.calls[0][1].onSuccess(prepared));
    expect(emergencyMutate).not.toHaveBeenCalled();
  });
  it("says there is no coverage and points to the plans instead of a generic error", () => {
    emergencyError = { reason: "NO_COVERAGE" };
    renderPortal();
    expect(
      screen.getByText(
        /Você já usou sua primeira consulta gratuita. Escolha um plano para continuar./,
      ),
    ).toBeTruthy();
    expect(screen.getByRole("button", { name: "Ver planos" })).toBeTruthy();
    expect(screen.queryByText(/não está disponível agora/)).toBeNull();
  });
});

// "Iniciar consulta grátis agora" at the end of the sign-up (PatientSignupWizard) navigates here
// with router state: the home starts the PA by itself, once, through the same start as its button.
describe("start from the end of the sign-up", () => {
  it("starts the paid path once, without a tap, and clears the router state", () => {
    const view = renderPortal({ evaStartEmergency: true });
    expect(paidMutate).toHaveBeenCalledTimes(1);
    expect(screen.getByTestId("router-state")).toHaveTextContent("null");
    expect(screen.getByTestId("patient-emergency-start")).toHaveAccessibleDescription(
      /Você autorizou: “Autorizo compartilhar minha identidade clínica para preparar meu pronto atendimento.”/,
    );
    view.rerender(portalTree({ evaStartEmergency: true }));
    view.rerender(portalTree({ evaStartEmergency: true }));
    expect(paidMutate).toHaveBeenCalledTimes(1);
  });

  it("goes on to the consultation exactly as the button does", () => {
    renderPortal({ evaStartEmergency: true });
    act(() =>
      paidMutate.mock.calls[0][1].onSuccess({
        syncId: "11111111-1111-4111-8111-111111111111",
        status: "READY",
        empresaId: "22222222-2222-4222-8222-222222222222",
        productId: "33333333-3333-4333-8333-333333333333",
        clientId: "44444444-4444-4444-8444-444444444444",
      }),
    );
    expect(emergencyMutate).toHaveBeenCalledTimes(1);
  });

  it("does nothing without the state", () => {
    renderPortal();
    renderPortal({ somethingElse: true });
    expect(paidMutate).not.toHaveBeenCalled();
  });

  it("does nothing when the patient has no paid coverage (the button stays as always)", () => {
    paidStatus = "PENDENTE";
    renderPortal({ evaStartEmergency: true });
    expect(paidMutate).not.toHaveBeenCalled();
    expect(screen.getByTestId("router-state")).toHaveTextContent("null");
  });

  it("gives up after the arrival window", () => {
    const now = Date.now();
    const clock = vi.spyOn(Date, "now");
    clock.mockReturnValue(now);
    paidStatus = "PENDENTE";
    const view = renderPortal({ evaStartEmergency: true });
    clock.mockReturnValue(now + 31_000);
    paidStatus = "PAGANTE";
    view.rerender(portalTree({ evaStartEmergency: true }));
    expect(screen.getByTestId("patient-emergency-start")).toBeEnabled();
    expect(paidMutate).not.toHaveBeenCalled();
    clock.mockRestore();
  });
});
