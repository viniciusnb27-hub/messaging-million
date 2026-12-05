import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import type { PatientSession } from "@/hooks/usePatientAuth";
import { PatientNativeLogin } from "@/components/patient/PatientNativeAuth";
import { PATIENT_PRIVACY_POLICY } from "@/lib/patient-privacy-policy";
import { PATIENT_TERMS_OF_USE } from "@/lib/patient-terms-of-use";
import { acceptLegalSteps, fillSignupWizard, typeSignupCode } from "./patient-signup-steps";

const mocks = vi.hoisted(() => ({
  auth: {
    session: { enabled: true, state: "anonymous" as const } as PatientSession,
    refresh: vi.fn(),
    accept: vi.fn(),
    lock: vi.fn(),
    signOut: vi.fn(),
  },
  patientAuthRequest: vi.fn(),
  patientDataRequest: vi.fn(),
}));

vi.mock("@/hooks/usePatientAuth", () => ({ usePatientAuth: () => mocks.auth }));
vi.mock("@/lib/patient-auth-client", () => ({
  patientAuthRequest: mocks.patientAuthRequest,
  patientDataRequest: mocks.patientDataRequest,
}));

const authenticatedWithoutPin: PatientSession & { completed: true } = {
  completed: true,
  enabled: true,
  state: "authenticated",
  pinConfigured: false,
  user: {
    id: "synthetic-patient",
    fullName: "Synthetic Patient",
    user_metadata: { full_name: "Synthetic Patient" },
  },
};
const authenticatedWithPin: PatientSession = {
  ...authenticatedWithoutPin,
  state: "authenticated",
  pinConfigured: true,
};

function loginTree() {
  return (
    <MemoryRouter initialEntries={["/login"]}>
      <Routes>
        <Route path="/login" element={<PatientNativeLogin />} />
        <Route path="/cliente/saude" element={<div>portal-health-route</div>} />
      </Routes>
    </MemoryRouter>
  );
}

function renderLogin() {
  const view = render(loginTree());
  expect(screen.getByRole("button", { name: "Já sou cliente" })).toBeInTheDocument();
  expect(screen.getByRole("button", { name: "Quero ser cliente" })).toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Quero ser cliente" }));
  return view;
}

async function completePasswordlessRegistration() {
  await fillSignupWizard({ name: "Synthetic Patient", cpf: "52998224725", phone: "41999998888" });
  await screen.findByPlaceholderText("Digite o código");
  typeSignupCode("123456");
}

describe("patient registration to native PIN transition", () => {
  beforeEach(() => {
    mocks.auth.session = { enabled: true, state: "anonymous" };
    mocks.auth.refresh.mockReset().mockResolvedValue(undefined);
    mocks.auth.accept.mockReset().mockImplementation((session: PatientSession) => {
      mocks.auth.session = session;
    });
    mocks.auth.lock.mockReset().mockResolvedValue(undefined);
    mocks.auth.signOut.mockReset().mockResolvedValue(undefined);
    mocks.patientAuthRequest.mockReset().mockImplementation(async (path: string) => {
      if (path === "/registration/start") return { challenge: "synthetic-registration-challenge" };
      if (path === "/registration/complete") return { completed: true };
      if (path === "/pin") return authenticatedWithPin;
      if (path === "/privacy/accept" || path === "/terms/accept") return { accepted: true };
      throw new Error(`Unexpected patient auth path: ${path}`);
    });
    mocks.patientDataRequest.mockReset().mockImplementation(async (_kind: string, name: string) => {
      if (name === "eva_patient_privacy_policy_status")
        return { accepted: false, ...PATIENT_PRIVACY_POLICY };
      if (name === "eva_patient_terms_status") return { accepted: false, ...PATIENT_TERMS_OF_USE };
      if (name === "eva_patient_clinic_trial_signup_grant")
        return { outcome: "GRANTED", status: "ATIVA", effectiveStatus: "ATIVA" };
      throw new Error(`Unexpected patient data call: ${name}`);
    });
  });

  afterEach(() => cleanup());

  it("does not authenticate or expose PIN setup for a completed-only response", async () => {
    renderLogin();
    await completePasswordlessRegistration();

    expect(await screen.findByRole("alert")).toHaveTextContent("Não foi possível concluir");
    expect(mocks.auth.accept).not.toHaveBeenCalled();
    expect(screen.queryByLabelText("PIN de 4 números")).not.toBeInTheDocument();
    expect(mocks.auth.session.state).toBe("anonymous");
  });

  it("accepts the authenticated completion, saves PIN4, and redirects without another OTP", async () => {
    mocks.patientAuthRequest.mockImplementation(async (path: string) => {
      if (path === "/registration/start") return { challenge: "synthetic-registration-challenge" };
      if (path === "/registration/complete") return authenticatedWithoutPin;
      if (path === "/pin") return authenticatedWithPin;
      if (path === "/privacy/accept" || path === "/terms/accept") return { accepted: true };
      throw new Error(`Unexpected patient auth path: ${path}`);
    });
    const view = renderLogin();
    await completePasswordlessRegistration();

    await waitFor(() => expect(mocks.auth.accept).toHaveBeenCalledWith(authenticatedWithoutPin));
    view.rerender(loginTree());
    expect(
      await screen.findByRole("heading", { name: "Crie seu PIN de acesso" }),
    ).toBeInTheDocument();

    fireEvent.change(screen.getByLabelText("PIN de 4 números"), { target: { value: "0583" } });
    fireEvent.change(screen.getByLabelText("Repita o PIN"), { target: { value: "0583" } });
    fireEvent.click(screen.getByRole("button", { name: "Salvar PIN" }));

    await waitFor(() =>
      expect(mocks.patientAuthRequest).toHaveBeenCalledWith("/pin", {
        pin: "0583",
        confirmation: "0583",
      }),
    );
    await waitFor(() => expect(mocks.auth.accept).toHaveBeenLastCalledWith(authenticatedWithPin));
    view.rerender(loginTree());
    await acceptLegalSteps();
    expect(
      await screen.findByText("Sua primeira consulta grátis está liberada."),
    ).toBeInTheDocument();
    expect(mocks.patientDataRequest).toHaveBeenCalledWith(
      "rpc",
      "eva_patient_clinic_trial_signup_grant",
      {},
    );
    fireEvent.click(screen.getByRole("button", { name: "Entrar no portal" }));
    view.rerender(loginTree());
    expect(await screen.findByText("portal-health-route")).toBeInTheDocument();
    expect(mocks.patientAuthRequest).not.toHaveBeenCalledWith("/otp/request", expect.anything());
    expect(mocks.patientAuthRequest).not.toHaveBeenCalledWith("/otp/verify", expect.anything());
  });
});
