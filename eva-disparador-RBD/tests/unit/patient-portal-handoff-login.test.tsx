// /login?cadastro=1#h=<token> (site pre-registration → portal sign-up → free first consultation).
// The token leaves the address bar on the first render, is exchanged once through the BFF, and
// the sign-up opens on the CPF with name and phone filled in; the WhatsApp code is still needed.
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { MemoryRouter, Route, Routes, useLocation } from "react-router-dom";
import type { PatientSession } from "@/hooks/usePatientAuth";
import { PatientNativeLogin } from "@/components/patient/PatientNativeAuth";
import { PATIENT_PRIVACY_POLICY } from "@/lib/patient-privacy-policy";
import { PATIENT_TERMS_OF_USE } from "@/lib/patient-terms-of-use";
import {
  capturePortalHandoffToken,
  forgetPortalHandoff,
  parsePortalHandoffPrefill,
  redeemPortalHandoff,
} from "@/lib/patient-portal-handoff";
import {
  acceptLegalSteps,
  answerCpf,
  chooseKind,
  createSignupPin,
  sendFromReview,
  typeSignupCode,
} from "./patient-signup-steps";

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

const token = "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-abcde";
const withoutPin: PatientSession & { completed: true } = {
  completed: true,
  enabled: true,
  state: "authenticated",
  pinConfigured: false,
  user: {
    id: "synthetic",
    fullName: "Maria da Silva",
    user_metadata: { full_name: "Maria da Silva" },
  },
};
const withPin: PatientSession = { ...withoutPin, state: "authenticated", pinConfigured: true };

function HealthProbe() {
  const location = useLocation();
  return <output data-testid="health-state">{JSON.stringify(location.state ?? null)}</output>;
}
function loginTree() {
  return (
    <MemoryRouter initialEntries={["/login?cadastro=1"]}>
      <Routes>
        <Route path="/login" element={<PatientNativeLogin />} />
        <Route path="/cliente/saude" element={<HealthProbe />} />
      </Routes>
    </MemoryRouter>
  );
}
function openFromSite(hash = `#h=${token}`) {
  window.history.replaceState(null, "", `/login?cadastro=1${hash}`);
  return render(loginTree());
}

beforeEach(() => {
  forgetPortalHandoff();
  mocks.auth.session = { enabled: true, state: "anonymous" };
  mocks.auth.refresh.mockReset().mockResolvedValue(undefined);
  mocks.auth.accept.mockReset().mockImplementation((session: PatientSession) => {
    mocks.auth.session = session;
  });
  mocks.auth.signOut.mockReset().mockResolvedValue(undefined);
  mocks.patientAuthRequest.mockReset().mockImplementation(async (path: string) => {
    if (path === "/registration/handoff")
      return { fullName: "Maria da Silva", phone: "41999998888" };
    if (path === "/registration/start") return { challenge: "synthetic.challenge" };
    if (path === "/registration/complete") return withoutPin;
    if (path === "/pin") return withPin;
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
afterEach(() => {
  cleanup();
  window.history.replaceState(null, "", "/");
});

describe("site handoff on the patient login", () => {
  it("removes the token from the address bar at once and opens the sign-up on the CPF", async () => {
    openFromSite();
    // Synchronously, on the first render: nothing after this sees the token in the URL.
    expect(window.location.hash).toBe("");
    expect(window.location.href).not.toContain(token);
    expect(window.location.search).toBe("?cadastro=1");
    expect(await screen.findByRole("heading", { name: "Qual é o seu CPF?" })).toBeInTheDocument();
    expect(mocks.patientAuthRequest).toHaveBeenCalledWith("/registration/handoff", { token });
    expect(
      mocks.patientAuthRequest.mock.calls.filter(([path]) => path === "/registration/handoff"),
    ).toHaveLength(1);
  });

  it("from the site to the free consultation: CPF, code, PIN, legal texts, start", async () => {
    const view = openFromSite();
    await answerCpf("52998224725");
    await sendFromReview();
    await screen.findByLabelText("Código de 6 dígitos");
    expect(mocks.patientAuthRequest).toHaveBeenCalledWith(
      "/registration/start",
      expect.objectContaining({ fullName: "Maria da Silva", phone: "41999998888" }),
    );
    typeSignupCode("123456");
    await waitFor(() => expect(mocks.auth.accept).toHaveBeenCalledWith(withoutPin));
    view.rerender(loginTree());
    await createSignupPin("0583");
    await waitFor(() => expect(mocks.auth.accept).toHaveBeenLastCalledWith(withPin));
    view.rerender(loginTree());
    await acceptLegalSteps();
    fireEvent.click(await screen.findByRole("button", { name: "Iniciar consulta grátis agora" }));
    view.rerender(loginTree());
    expect(await screen.findByTestId("health-state")).toHaveTextContent(
      '{"evaStartEmergency":true}',
    );
    // The token went to the BFF once, and only the BFF.
    expect(
      mocks.patientAuthRequest.mock.calls.filter(([, body]) =>
        JSON.stringify(body ?? {}).includes(token),
      ),
    ).toEqual([["/registration/handoff", { token }]]);
  });

  it("Entrar no portal at the end opens the home without starting anything", async () => {
    const view = openFromSite();
    await answerCpf("52998224725");
    await sendFromReview();
    await screen.findByLabelText("Código de 6 dígitos");
    typeSignupCode("123456");
    await waitFor(() => expect(mocks.auth.accept).toHaveBeenCalledWith(withoutPin));
    view.rerender(loginTree());
    await createSignupPin("0583");
    await waitFor(() => expect(mocks.auth.accept).toHaveBeenLastCalledWith(withPin));
    view.rerender(loginTree());
    await acceptLegalSteps();
    // Wait for the trial answer: while it loads, "Entrar no portal" is the disabled placeholder.
    await screen.findByRole("button", { name: "Iniciar consulta grátis agora" });
    fireEvent.click(screen.getByRole("button", { name: "Entrar no portal" }));
    view.rerender(loginTree());
    expect(await screen.findByTestId("health-state")).toHaveTextContent("null");
  });

  it.each([
    ["an empty answer", async () => ({})],
    ["a refusal", async () => Promise.reject(new Error("patient_auth_unavailable"))],
  ])("with %s the normal sign-up opens, silently", async (_label, answer) => {
    mocks.patientAuthRequest.mockImplementation(async (path: string) =>
      path === "/registration/handoff" ? answer() : { challenge: "synthetic.challenge" },
    );
    openFromSite();
    expect(
      await screen.findByRole("heading", { name: "Para quem é o cadastro?" }),
    ).toBeInTheDocument();
    expect(screen.queryByRole("alert")).toBeNull();
    expect(window.location.hash).toBe("");
  });

  it("a malformed fragment is removed and nothing is redeemed", async () => {
    openFromSite("#h=short");
    expect(window.location.hash).toBe("");
    expect(
      await screen.findByRole("heading", { name: "Para quem é o cadastro?" }),
    ).toBeInTheDocument();
    expect(mocks.patientAuthRequest).not.toHaveBeenCalledWith(
      "/registration/handoff",
      expect.anything(),
    );
  });

  it("without a fragment nothing changes", async () => {
    window.history.replaceState(null, "", "/login?cadastro=1#outra-coisa");
    render(loginTree());
    expect(window.location.hash).toBe("#outra-coisa");
    expect(screen.getByRole("heading", { name: "Para quem é o cadastro?" })).toBeInTheDocument();
    expect(mocks.patientAuthRequest).not.toHaveBeenCalled();
  });
});

// Shared phone: the next person on the same tab never sees the previous person's data.
describe("site handoff is for one sign-up only", () => {
  it("after leaving the sign-up (for example Sair and back to /login) nothing is prefilled", async () => {
    openFromSite();
    await screen.findByRole("heading", { name: "Qual é o seu CPF?" });
    // The portal route replaces the login (no page reload), then the person signs out.
    cleanup();
    window.history.replaceState(null, "", "/login");
    render(loginTree());
    expect(capturePortalHandoffToken()).toBeNull();
    chooseKind();
    expect(await screen.findByLabelText("Nome completo")).toHaveValue("");
    expect(
      mocks.patientAuthRequest.mock.calls.filter(([path]) => path === "/registration/handoff"),
    ).toHaveLength(1);
  });

  it("cancelling the sign-up drops the prefill in the same screen", async () => {
    openFromSite();
    await screen.findByRole("heading", { name: "Qual é o seu CPF?" });
    fireEvent.click(screen.getByRole("button", { name: "Voltar" }));
    await screen.findByLabelText("Nome completo");
    fireEvent.click(screen.getByRole("button", { name: "Voltar" }));
    await screen.findByRole("heading", { name: "Para quem é o cadastro?" });
    fireEvent.click(screen.getByRole("button", { name: "Voltar" }));
    fireEvent.click(await screen.findByRole("button", { name: "Quero ser cliente" }));
    chooseKind();
    expect(await screen.findByLabelText("Nome completo")).toHaveValue("");
  });

  it("signing out forgets a token still waiting for its exchange", () => {
    window.history.replaceState(null, "", `/login#h=${token}`);
    expect(capturePortalHandoffToken()).toBe(token);
    forgetPortalHandoff();
    expect(capturePortalHandoffToken()).toBeNull();
  });
});

describe("handoff exchange timing", () => {
  afterEach(() => vi.useRealTimers());

  it("a slow answer (9 s) still fills the sign-up", async () => {
    vi.useFakeTimers();
    mocks.patientAuthRequest.mockImplementation(
      () =>
        new Promise((resolve) =>
          setTimeout(() => resolve({ fullName: "Maria da Silva", phone: "41999998888" }), 9_000),
        ),
    );
    const pending = redeemPortalHandoff(token);
    await vi.advanceTimersByTimeAsync(9_000);
    await expect(pending).resolves.toEqual({ fullName: "Maria da Silva", phone: "41999998888" });
  });

  it("no answer in 15 s: the normal sign-up", async () => {
    vi.useFakeTimers();
    mocks.patientAuthRequest.mockImplementation(() => new Promise(() => undefined));
    const pending = redeemPortalHandoff(token);
    await vi.advanceTimersByTimeAsync(15_000);
    await expect(pending).resolves.toBeNull();
  });

  it("while it runs every caller shares one exchange; once settled it is not kept", async () => {
    mocks.patientAuthRequest.mockResolvedValue({
      fullName: "Maria da Silva",
      phone: "41999998888",
    });
    const first = redeemPortalHandoff(token);
    expect(redeemPortalHandoff(token)).toBe(first);
    await first;
    mocks.patientAuthRequest.mockResolvedValue({});
    await expect(redeemPortalHandoff(token)).resolves.toBeNull();
    expect(mocks.patientAuthRequest).toHaveBeenCalledTimes(2);
  });
});

describe("handoff helpers", () => {
  it("keeps the router's history state when it removes the fragment", () => {
    window.history.replaceState({ usr: null, key: "k1", idx: 0 }, "", `/login#h=${token}`);
    expect(capturePortalHandoffToken()).toBe(token);
    expect(window.history.state).toEqual({ usr: null, key: "k1", idx: 0 });
    expect(window.location.pathname).toBe("/login");
    // Strict Mode renders twice: the second read, before the exchange, keeps the same token.
    expect(capturePortalHandoffToken()).toBe(token);
    // Starting the exchange consumes it.
    mocks.patientAuthRequest.mockResolvedValue({});
    void redeemPortalHandoff(token);
    expect(capturePortalHandoffToken()).toBeNull();
  });

  it("accepts only a name and a valid mobile from the BFF", () => {
    expect(
      parsePortalHandoffPrefill({ fullName: " Maria  da Silva ", phone: "41999998888" }),
    ).toEqual({
      fullName: "Maria da Silva",
      phone: "41999998888",
    });
    expect(parsePortalHandoffPrefill({ fullName: "Maria", phone: "4133334444" })).toBeNull();
    expect(parsePortalHandoffPrefill({ fullName: "M", phone: "41999998888" })).toBeNull();
    expect(parsePortalHandoffPrefill({})).toBeNull();
    expect(parsePortalHandoffPrefill(null)).toBeNull();
  });
});
