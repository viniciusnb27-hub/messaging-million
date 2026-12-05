import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

const trialMutate = vi.fn();
const emergencyMutate = vi.fn();
const refetch = vi.fn(async () => ({ error: null }));
let eligibility: any = { eligible: true, trialAvailable: true };
let eligibilityLoading = false;
let eligibilityError: unknown = null;
let planContext: any = { data: { identityRequired: false }, isLoading: false, error: null };
let accountOnly = true;
let user: any = { id: "patient" };
let emergencyState: any = { error: null, data: null };

vi.mock("@/hooks/usePatientAuth", () => ({
  usePatientCompatibleAuth: () => ({ user, signOut: vi.fn() }),
}));
vi.mock("@/lib/patient-auth-client", () => ({ isPatientBffEnabled: () => true }));
vi.mock("@/components/patient/PatientPlansPanel", () => ({ default: () => null }));
vi.mock("@/lib/patient-plan-client", () => ({ usePatientPlanContext: () => planContext }));
vi.mock("@/lib/eva/clinic-client", () => ({
  usePrefetchClinicTimes: () => undefined,
  useClientHealthPortal: () => ({
    data: accountOnly
      ? { accountOnly: true, clinicLinkPending: true, readiness: null, snapshot: null }
      : {
          readiness: { trialAvailable: true, paidBenefitRecorded: false, canRequest: true },
          snapshot: null,
        },
    isLoading: false,
    isFetching: false,
    error: null,
    refetch,
  }),
  useClientPaymentPortal: () => ({ data: null }),
  useClientAppointmentRequest: () => ({ mutate: vi.fn(), isPending: false, reset: vi.fn() }),
  useClinicPatientTrialEligibility: () => ({
    data: eligibility,
    isLoading: eligibilityLoading,
    error: eligibilityError,
    refetch: vi.fn(),
  }),
  useClinicPatientTrial: () => ({ mutate: trialMutate, isPending: false, error: null }),
  useClinicPatientPaidPreparation: () => ({ mutate: vi.fn(), isPending: false, error: null }),
  useClinicEmergencySession: () => ({
    mutate: emergencyMutate,
    isPending: false,
    reset: vi.fn(),
    error: emergencyState.error,
    data: emergencyState.data,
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

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
  eligibility = { eligible: true, trialAvailable: true };
  eligibilityLoading = false;
  eligibilityError = null;
  planContext = { data: { identityRequired: false }, isLoading: false, error: null };
  accountOnly = true;
  user = { id: "patient" };
  emergencyState = { error: null, data: null };
});

describe("native trial portal runtime", () => {
  const prepared = {
    trialId: "trial-id",
    empresaId: "company",
    productId: "product",
    clientId: "patient",
    providerPlanId: 207,
    externalEffects: false,
  };
  async function startTrial() {
    const button = await screen.findByRole("button", { name: "Fazer primeira consulta gratuita" });
    fireEvent.click(button);
    return button;
  }
  it("quotes the consent next to the button and prepares once on click", async () => {
    renderPortal();
    const button = await screen.findByRole("button", { name: "Fazer primeira consulta gratuita" });
    expect(screen.queryByRole("checkbox")).toBeNull();
    expect(button).toBeEnabled();
    expect(button).toHaveAccessibleDescription(
      /Ao iniciar, você autoriza: “Autorizo compartilhar minha identidade clínica para preparar esta consulta gratuita.”/,
    );
    expect(screen.getByRole("link", { name: "Saiba mais" })).toHaveAttribute(
      "href",
      "/privacidade",
    );
    expect(document.getElementById("patient-plan-options")).not.toBeInTheDocument();
    expect(trialMutate).not.toHaveBeenCalled();
    fireEvent.click(button);
    expect(trialMutate).toHaveBeenCalledTimes(1);
    expect(button).toHaveAccessibleDescription(/Você autorizou: “Autorizo compartilhar/);
  });
  it("hides CTA when server eligibility is false", async () => {
    eligibility = { eligible: false, trialAvailable: true };
    renderPortal();
    await waitFor(() =>
      expect(screen.queryByTestId("patient-emergency-start")).not.toBeInTheDocument(),
    );
  });
  it("offers plans when the server explicitly says the free trial is unavailable", async () => {
    eligibility = { eligible: false, trialAvailable: false };
    renderPortal();
    expect(
      await screen.findByRole("heading", { name: "Seu acesso está pronto" }),
    ).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Fazer primeira consulta gratuita" })).toBeNull();
    expect(
      screen.getByText(/Não foi possível liberar uma consulta gratuita neste momento/i),
    ).toBeInTheDocument();
    expect(screen.queryByText(/você já usou/i)).toBeNull();
    // Plans live in Financeiro; the start page only links to it.
    fireEvent.click(screen.getByRole("button", { name: "Consultar planos" }));
    expect(await screen.findByRole("heading", { name: "Meu financeiro" })).toBeInTheDocument();
  });
  it("requires CPF confirmation before presenting plans when identity is missing", async () => {
    eligibility = { eligible: false, trialAvailable: false };
    planContext = { data: { identityRequired: true }, isLoading: false, error: null };
    renderPortal();
    expect(
      await screen.findByRole("heading", { name: "Seu acesso está pronto" }),
    ).toBeInTheDocument();
    expect(screen.getByText(/precisamos confirmar seu CPF/i)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Consultar planos" })).toBeNull();
    expect(screen.queryByText(/Não foi possível liberar uma consulta gratuita/i)).toBeNull();
  });
  it("does not treat unknown eligibility as free or ineligible", async () => {
    eligibility = undefined;
    eligibilityLoading = true;
    renderPortal();
    expect(
      await screen.findByRole("heading", { name: "Seu acesso está pronto" }),
    ).toBeInTheDocument();
    expect(screen.getByText(/Estamos conferindo qual opção está disponível/i)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Fazer primeira consulta gratuita" })).toBeNull();
    expect(screen.queryByRole("button", { name: "Consultar planos" })).toBeNull();
  });
  it("does not call emergency before prepare resolves", async () => {
    renderPortal();
    fireEvent.click(
      await screen.findByRole("button", { name: "Fazer primeira consulta gratuita" }),
    );
    expect(emergencyMutate).not.toHaveBeenCalled();
  });
  it.each(["READY", "VERIFIED", "UNKNOWN"])(
    "opens P.A. in the same click after %s preparation",
    async (status) => {
      renderPortal();
      await startTrial();
      act(() => trialMutate.mock.calls[0][1].onSuccess({ ...prepared, status }));
      expect(emergencyMutate).toHaveBeenCalledTimes(1);
      expect(emergencyMutate.mock.calls[0][0]).toEqual({
        empresaId: "company",
        productId: "product",
        beneficiaryClientId: "patient",
        trialProvisioningId: "trial-id",
        ...(status === "UNKNOWN" ? { reconcileTrial: true } : {}),
      });
    },
  );
  it("does not issue duplicate prepares during a double click", async () => {
    renderPortal();
    const button = await startTrial();
    fireEvent.click(button);
    expect(trialMutate).toHaveBeenCalledTimes(1);
  });
  it("does not open P.A. after failed preparation and allows a safe prepare retry", async () => {
    renderPortal();
    const button = await startTrial();
    act(() => trialMutate.mock.calls[0][1].onError(new Error("denied")));
    expect(emergencyMutate).not.toHaveBeenCalled();
    fireEvent.click(button);
    expect(trialMutate).toHaveBeenCalledTimes(2);
  });
  it("prepares again after the first P.A. call failed instead of a dead button", async () => {
    renderPortal();
    const button = await startTrial();
    act(() => trialMutate.mock.calls[0][1].onSuccess({ ...prepared, status: "READY" }));
    expect(emergencyMutate).toHaveBeenCalledTimes(1);
    act(() => {
      emergencyMutate.mock.calls[0][1].onError(new Error("clinic_provider_not_ready"));
      emergencyMutate.mock.calls[0][1].onSettled();
      trialMutate.mock.calls[0][1].onSettled({ ...prepared, status: "READY" }, null);
    });
    // The consent given by the first tap stays given for the retry.
    expect(button).toHaveAccessibleDescription(/Você autorizou: “Autorizo compartilhar/);
    fireEvent.click(button);
    expect(trialMutate).toHaveBeenCalledTimes(2);
  });
  it.each([
    [{ error: new Error("patient_operation_failed"), data: null }, /não está disponível agora/],
    [{ error: null, data: { status: "UNKNOWN" } }, /Não conseguimos confirmar/],
  ])("shows P.A. feedback on the first-access card too (%#)", async (state, text) => {
    emergencyState = state;
    renderPortal();
    expect(await screen.findByText(text)).toBeInTheDocument();
    expect(screen.getAllByRole("link", { name: /WhatsApp/ }).length).toBeGreaterThan(0);
  });
  it("does not open P.A. when another worker owns enrollment", async () => {
    renderPortal();
    await startTrial();
    act(() => trialMutate.mock.calls[0][1].onSuccess({ ...prepared, status: "IN_PROGRESS" }));
    expect(emergencyMutate).not.toHaveBeenCalled();
  });
  it("discards stale preparation after the portal is unmounted", async () => {
    const view = renderPortal();
    await startTrial();
    view.unmount();
    act(() => trialMutate.mock.calls[0][1].onSuccess({ ...prepared, status: "READY" }));
    expect(emergencyMutate).not.toHaveBeenCalled();
  });
});
