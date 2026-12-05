// The site's pre-registration handoff in the sign-up wizard (name and phone prefilled, opening on
// the CPF) and the "Iniciar consulta grátis agora" end. The phone still needs the WhatsApp code.
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { PatientSession } from "@/hooks/usePatientAuth";
import PatientSignupWizard from "@/components/patient/PatientSignupWizard";
import { PATIENT_PRIVACY_POLICY } from "@/lib/patient-privacy-policy";
import { PATIENT_TERMS_OF_USE } from "@/lib/patient-terms-of-use";
import {
  answerCpf,
  answerName,
  answerPhone,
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

const signedIn: PatientSession & { completed: true } = {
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
const handlers = {
  onCancel: vi.fn(),
  onExistingAccess: vi.fn(),
  onStarted: vi.fn(),
  onFinished: vi.fn(),
  onPinCodeExpired: vi.fn(),
};
function renderWizard(props: Partial<Parameters<typeof PatientSignupWizard>[0]> = {}) {
  return render(<PatientSignupWizard {...handlers} {...props} />);
}

beforeEach(() => {
  mocks.auth.session = { enabled: true, state: "anonymous" };
  mocks.auth.accept.mockReset().mockImplementation((session: PatientSession) => {
    mocks.auth.session = session;
  });
  mocks.patientAuthRequest.mockReset();
  mocks.patientDataRequest.mockReset();
  Object.values(handlers).forEach((handler) => handler.mockReset());
});
afterEach(() => cleanup());

describe("PatientSignupWizard: handoff from the site", () => {
  it("opens on the CPF, goes to the review and still asks for the WhatsApp code", async () => {
    mocks.patientAuthRequest.mockResolvedValue({ challenge: "synthetic.challenge" });
    renderWizard({
      initialName: "  Maria   da Silva ",
      initialPhone: "41999998888",
      fromHandoff: true,
    });
    expect(screen.getByRole("heading", { name: "Qual é o seu CPF?" })).toBeInTheDocument();
    expect(screen.queryByRole("heading", { name: "Para quem é o cadastro?" })).toBeNull();
    await answerCpf("52998224725");
    await screen.findByRole("heading", { name: "Confira seus dados" });
    expect(screen.getByText("Maria da Silva")).toBeInTheDocument();
    expect(screen.getByText("(41) 99999-8888")).toBeInTheDocument();
    // Nothing reaches the server before the patient asks for the code.
    expect(mocks.patientAuthRequest).not.toHaveBeenCalled();
    await sendFromReview();
    await screen.findByLabelText("Código de 6 dígitos");
    expect(mocks.patientAuthRequest).toHaveBeenCalledWith("/registration/start", {
      fullName: "Maria da Silva",
      cpf: "52998224725",
      phone: "41999998888",
      consentVersion: "portal-patient-registration-v2",
      consentAccepted: true,
    });
    expect(handlers.onStarted).not.toHaveBeenCalled();
  });

  it("keeps everything editable: Alterar the phone and come back to the review", async () => {
    renderWizard({ initialName: "Maria da Silva", initialPhone: "41999998888", fromHandoff: true });
    await answerCpf("52998224725");
    await screen.findByRole("heading", { name: "Confira seus dados" });
    fireEvent.click(screen.getByRole("button", { name: "Alterar celular" }));
    await answerPhone("41988887777");
    await screen.findByRole("heading", { name: "Confira seus dados" });
    expect(screen.getByText("(41) 98888-7777")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Alterar nome" }));
    await answerName("Maria Souza");
    await screen.findByRole("heading", { name: "Confira seus dados" });
    expect(screen.getByText("Maria Souza")).toBeInTheDocument();
  });

  it("Voltar from the CPF shows the prefilled name", async () => {
    renderWizard({ initialName: "Maria da Silva", initialPhone: "41999998888", fromHandoff: true });
    fireEvent.click(screen.getByRole("button", { name: "Voltar" }));
    expect(await screen.findByLabelText("Nome completo")).toHaveValue("Maria da Silva");
  });

  it.each([
    [
      "an invalid phone",
      { initialName: "Maria da Silva", initialPhone: "4133334444", fromHandoff: true },
    ],
    ["an invalid name", { initialName: "M", initialPhone: "41999998888", fromHandoff: true }],
    ["no handoff flag", { initialName: "Maria da Silva", initialPhone: "41999998888" }],
  ])("with %s it opens as always, on Para quem é o cadastro", (_label, props) => {
    renderWizard(props);
    expect(screen.getByRole("heading", { name: "Para quem é o cadastro?" })).toBeInTheDocument();
  });

  it("without the handoff skip, the phone step keeps the prefilled number", async () => {
    renderWizard({ initialName: "Maria da Silva", initialPhone: "41999998888" });
    chooseKind();
    await answerName("Maria da Silva");
    await answerCpf("52998224725");
    expect(await screen.findByLabelText("Celular com DDD")).toHaveValue("(41) 99999-8888");
  });
});

async function finishSignup(trial: Record<string, unknown> | Error) {
  mocks.patientAuthRequest.mockImplementation(async (path: string) =>
    path === "/registration/start"
      ? { challenge: "synthetic.challenge" }
      : path === "/registration/complete"
        ? signedIn
        : { ...signedIn, pinConfigured: true },
  );
  mocks.patientDataRequest.mockImplementation(async (_kind: string, name: string) =>
    name === "eva_patient_clinic_trial_signup_grant"
      ? trial instanceof Error
        ? Promise.reject(trial)
        : trial
      : name === "eva_patient_privacy_policy_status"
        ? { accepted: true, ...PATIENT_PRIVACY_POLICY }
        : { accepted: true, ...PATIENT_TERMS_OF_USE },
  );
  renderWizard({ initialName: "Maria da Silva", initialPhone: "41999998888", fromHandoff: true });
  await answerCpf("52998224725");
  await sendFromReview();
  await screen.findByLabelText("Código de 6 dígitos");
  typeSignupCode("123456");
  await createSignupPin("4826");
  await screen.findByText("Cadastro concluído");
}

describe("PatientSignupWizard: end of the sign-up", () => {
  it("first free consultation live: the main action starts it, quoting the consent", async () => {
    await finishSignup({ outcome: "GRANTED", status: "ATIVA", effectiveStatus: "ATIVA" });
    const start = await screen.findByRole("button", { name: "Iniciar consulta grátis agora" });
    expect(start).toHaveAccessibleDescription(
      "Ao iniciar, você autoriza: “Autorizo compartilhar minha identidade clínica para preparar meu pronto atendimento.”",
    );
    fireEvent.click(start);
    expect(handlers.onFinished).toHaveBeenCalledWith({ startConsultation: true });
  });

  it("first free consultation live: Entrar no portal stays as the other option", async () => {
    await finishSignup({ outcome: "EXISTING", status: "ATIVA", effectiveStatus: "ATIVA" });
    await screen.findByRole("button", { name: "Iniciar consulta grátis agora" });
    fireEvent.click(screen.getByRole("button", { name: "Entrar no portal" }));
    expect(handlers.onFinished).toHaveBeenCalledTimes(1);
    expect(handlers.onFinished.mock.calls[0]).toEqual([]);
  });

  it.each([
    [{ outcome: "DISABLED" }],
    [{ outcome: "SKIPPED", skipReason: "PROVIDER_PATIENT" }],
    [{ outcome: "DENIED", denyReason: "PHONE_ALREADY_USED" }],
    // Granted but not active yet (for example, the name is in review): nothing to start.
    [{ outcome: "GRANTED", status: "CONCEDIDA", effectiveStatus: "CONCEDIDA" }],
  ])("trial answer %o: no start button, only Entrar no portal", async (trial) => {
    await finishSignup(trial);
    await waitFor(() =>
      expect(screen.getByRole("button", { name: "Entrar no portal" })).toBeEnabled(),
    );
    expect(screen.queryByRole("button", { name: "Iniciar consulta grátis agora" })).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "Entrar no portal" }));
    expect(handlers.onFinished.mock.calls[0]).toEqual([]);
  });

  it("the trial request failing: no start button", async () => {
    await finishSignup(new Error("patient_operation_failed"));
    await waitFor(() =>
      expect(screen.getByRole("button", { name: "Entrar no portal" })).toBeEnabled(),
    );
    expect(screen.queryByRole("button", { name: "Iniciar consulta grátis agora" })).toBeNull();
  });
});
