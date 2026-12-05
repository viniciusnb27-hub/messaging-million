import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

// The portal home with an open video visit: "Encerrar consulta" sits under
// "Continuar pronto atendimento" and blocks reopening the old link meanwhile.
const emergencyMutate = vi.fn();
const emergencyReset = vi.fn();
const cancelMutate = vi.fn();
let cancelPending = false;
let cancelAvailable: boolean | undefined = true;
let sessionStatus: string | null = "ACTIVE";
const paidPrepareMutate = vi.fn();
// Paying patient seen by the native plan read (what the sign-up auto-start needs).
let planData: unknown = undefined;

vi.mock("@/hooks/usePatientAuth", () => ({
  usePatientCompatibleAuth: () => ({ user: { id: "patient" }, signOut: vi.fn() }),
}));
vi.mock("@/lib/patient-auth-client", () => ({ isPatientBffEnabled: () => false }));
vi.mock("@/components/patient/PatientPlansPanel", () => ({ default: () => null }));
vi.mock("@/lib/patient-plan-client", () => ({
  usePatientPlanContext: () => ({ data: planData, isLoading: false, error: null }),
}));
vi.mock("@/lib/eva/clinic-emergency-cancel", () => ({
  useClinicEmergencySessionCancel: () => ({ mutate: cancelMutate, isPending: cancelPending }),
  useClinicEmergencyCancelAvailability: () => ({ data: cancelAvailable }),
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
        paidBenefitRecorded: true,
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
  useClinicPatientPaidPreparation: () => ({
    mutate: paidPrepareMutate,
    isPending: false,
    error: null,
  }),
  useClinicEmergencySession: () => ({
    mutate: emergencyMutate,
    isPending: false,
    reset: emergencyReset,
    data: null,
  }),
  useClinicCatalog: () => ({ data: [], error: null, isFetching: false }),
  isPatientPortalAccountOnlyState: () => false,
  isSafeEmergencySessionUrl: () => false,
  clinicOnboardingMessage: () => "",
}));
vi.mock("@/lib/patient-clinic-return", () => ({
  parseClinicReturn: () => null,
  patientPortalRecoveryUrl: () => null,
}));

import ClientHealthPortalPage from "@/pages/ClientHealthPortalPage";
import { patientEmergencyAutostartState } from "@/lib/patient-emergency-autostart";

function renderPortal(state?: unknown) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <MemoryRouter initialEntries={[{ pathname: "/cliente/saude", state }]}>
      <QueryClientProvider client={client}>
        <ClientHealthPortalPage />
      </QueryClientProvider>
    </MemoryRouter>,
  );
}

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
  cancelPending = false;
  cancelAvailable = true;
  sessionStatus = "ACTIVE";
  planData = undefined;
});

describe("portal: encerrar o pronto atendimento em aberto", () => {
  it("offers 'Encerrar consulta' next to 'Continuar pronto atendimento'", () => {
    renderPortal();
    expect(screen.getByRole("button", { name: /Continuar pronto atendimento/ })).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Encerrar consulta" }));
    fireEvent.click(screen.getByRole("button", { name: "Sim, encerrar consulta" }));
    expect(cancelMutate).toHaveBeenCalledTimes(1);
    expect(cancelMutate.mock.calls[0][0]).toEqual({
      empresaId: "company",
      productId: "product",
      beneficiaryClientId: "holder",
    });
    expect(emergencyMutate).not.toHaveBeenCalled();
  });

  it("hides it without an open visit", () => {
    sessionStatus = null;
    renderPortal();
    expect(screen.queryByRole("button", { name: "Encerrar consulta" })).toBeNull();
    expect(screen.getByRole("button", { name: /Iniciar pronto atendimento/ })).toBeTruthy();
  });

  it("does not reopen the old link while the cancel runs", () => {
    cancelPending = true;
    renderPortal();
    const resume = screen.getByRole("button", { name: /Continuar pronto atendimento/ });
    expect((resume as HTMLButtonElement).disabled).toBe(true);
    fireEvent.click(resume);
    expect(emergencyMutate).not.toHaveBeenCalled();
  });

  it("after the end, drops the previous PA result so a new visit starts clean", () => {
    cancelMutate.mockImplementation((_scope, options: { onSuccess: (r: unknown) => void }) =>
      options.onSuccess({ outcome: "CANCELED", newVisitAvailable: true }),
    );
    renderPortal();
    fireEvent.click(screen.getByRole("button", { name: "Encerrar consulta" }));
    fireEvent.click(screen.getByRole("button", { name: "Sim, encerrar consulta" }));
    expect(emergencyReset).toHaveBeenCalled();
    expect(screen.getByText(/Consulta encerrada\. Você saiu da fila/)).toBeTruthy();
  });

  it("hides 'Encerrar consulta' when the server does not offer it (flag off, old free visit)", () => {
    cancelAvailable = false;
    renderPortal();
    expect(screen.getByRole("button", { name: /Continuar pronto atendimento/ })).toBeTruthy();
    expect(screen.queryByRole("button", { name: "Encerrar consulta" })).toBeNull();
  });

  it("after the end, 'Continuar' disappears at once (before the readiness is read again)", () => {
    cancelMutate.mockImplementation((_scope, options: { onSuccess: (r: unknown) => void }) =>
      options.onSuccess({ outcome: "CANCELED", newVisitAvailable: true }),
    );
    renderPortal();
    fireEvent.click(screen.getByRole("button", { name: "Encerrar consulta" }));
    fireEvent.click(screen.getByRole("button", { name: "Sim, encerrar consulta" }));
    expect(screen.queryByRole("button", { name: /Continuar pronto atendimento/ })).toBeNull();
    expect(screen.queryByRole("button", { name: "Encerrar consulta" })).toBeNull();
    expect(screen.getByRole("button", { name: /Iniciar pronto atendimento/ })).toBeTruthy();
  });

  it("after the end, ONE tap starts the new visit once the readiness is read again (no 2nd tap, no duplicate)", () => {
    cancelMutate.mockImplementation((_scope, options: { onSuccess: (r: unknown) => void }) =>
      options.onSuccess({ outcome: "CANCELED", newVisitAvailable: true }),
    );
    const view = renderPortal();
    fireEvent.click(screen.getByRole("button", { name: "Encerrar consulta" }));
    fireEvent.click(screen.getByRole("button", { name: "Sim, encerrar consulta" }));
    // The readiness on screen is still the old one (ACTIVE): the tap is kept, not lost.
    fireEvent.click(screen.getByRole("button", { name: /Iniciar pronto atendimento/ }));
    expect(emergencyMutate).not.toHaveBeenCalled();
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    sessionStatus = null;
    view.rerender(
      <MemoryRouter initialEntries={[{ pathname: "/cliente/saude" }]}>
        <QueryClientProvider client={client}>
          <ClientHealthPortalPage />
        </QueryClientProvider>
      </MemoryRouter>,
    );
    expect(emergencyMutate).toHaveBeenCalledTimes(1);
    view.rerender(
      <MemoryRouter initialEntries={[{ pathname: "/cliente/saude" }]}>
        <QueryClientProvider client={client}>
          <ClientHealthPortalPage />
        </QueryClientProvider>
      </MemoryRouter>,
    );
    expect(emergencyMutate).toHaveBeenCalledTimes(1);
  });
});

describe("portal: início automático do PA depois do cadastro", () => {
  const paying = {
    financial: {
      canConsultPaid: true,
      status: "PAGANTE",
      coverageUntil: new Date(Date.now() + 86_400_000).toISOString(),
    },
  };

  it("control: without an open visit, the sign-up state starts the PA once", () => {
    planData = paying;
    sessionStatus = null;
    renderPortal(patientEmergencyAutostartState());
    expect(paidPrepareMutate).toHaveBeenCalledTimes(1);
  });

  it("with an ACTIVE visit it never starts one, not even after 'Encerrar consulta'", () => {
    planData = paying;
    cancelMutate.mockImplementation((_scope, options: { onSuccess: (r: unknown) => void }) =>
      options.onSuccess({ outcome: "CANCELED", newVisitAvailable: true }),
    );
    renderPortal(patientEmergencyAutostartState());
    expect(paidPrepareMutate).not.toHaveBeenCalled();
    expect(emergencyMutate).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole("button", { name: "Encerrar consulta" }));
    fireEvent.click(screen.getByRole("button", { name: "Sim, encerrar consulta" }));
    expect(screen.getByRole("button", { name: /Iniciar pronto atendimento/ })).toBeTruthy();
    expect(paidPrepareMutate).not.toHaveBeenCalled();
    expect(emergencyMutate).not.toHaveBeenCalled();
  });
});
